import SwiftUI

/// ⌘, — a list of sections on the left, like Antigravity, Codex and Claude.
struct SettingsView: View {
    @AppStorage("settingsTab") private var tab = "accounts"
    private let sections = [("accounts", "Accounts", "person.crop.circle"), ("models", "Models", "cpu"),
                            ("instructions", "Instructions", "text.quote"), ("memory", "Memory", "brain"), ("permissions", "Permissions", "shield"), ("connections", "Connections", "link"), ("appearance", "Appearance", "circle.lefthalf.filled"),
                            ("shortcuts", "Shortcuts", "keyboard"), ("updates", "Updates", "arrow.down.circle")]

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(sections, id: \.0) { id, name, icon in
                    Button { tab = id } label: {
                        HStack(spacing: 8) {
                            Image(systemName: icon).font(.system(size: 12)).frame(width: 16)
                            Text(name).font(Fonts.small)
                            Spacer()
                        }
                        .foregroundStyle(tab == id ? Palette.text : Palette.text2)
                        .padding(.horizontal, 8).frame(height: 32)
                        .background(tab == id ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(12)
            .frame(width: 200)
            .background(Palette.sidebar)
            Rectangle().fill(Palette.border).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                Text(sections.first { $0.0 == tab }?.1 ?? "").font(Fonts.title).foregroundStyle(Palette.text)
                    .padding(.horizontal, 24).padding(.top, 20)
                Group {
                    switch tab {
                    case "models": ModelsTab()
                    case "instructions": InstructionsTab()
                    case "memory": MemoryTab()
                    case "permissions": PermissionsTab()
                    case "connections": ScrollView { GrokBotsCard().padding(24) }
                    case "appearance": AppearanceTab()
                    case "shortcuts": ShortcutsTab()
                    case "updates": UpdatesTab()
                    default: AccountsTab()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .background(Palette.bg)
        }
        .frame(width: 760, height: 480)
    }
}

private struct AccountsTab: View {
    @Environment(Accounts.self) private var accounts
    @StateObject private var confirm = Box<Provider?>(nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Meldryn signs in through each company’s own tool. It never sees your passwords.")
                .font(Fonts.small).foregroundStyle(Palette.text2)
            VStack(spacing: 0) {
                ForEach([Provider.claude, .openai, .grok], id: \.self) { p in
                    AccountRow(provider: p, account: accounts.byProvider[p]) { confirm.value = p }
                    if p != .grok { Divider().overlay(Palette.border) }
                }
            }
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
        }
        .padding(24)
        .onAppear { accounts.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in accounts.refresh() }
        .confirmationDialog("Sign out of \(confirm.value?.name ?? "")?", isPresented: .init(get: { confirm.value != nil }, set: { if !$0 { confirm.value = nil } })) {
            Button("Sign out", role: .destructive) { if let p = confirm.value { accounts.signOut(p) } }
        } message: {
            Text("Sessions with this model stop working until you sign in again. This also signs you out of \(confirm.value.flatMap { accounts.byProvider[$0]?.tool } ?? "its tool") in Terminal.")
        }
    }
}

private struct AccountRow: View {
    @Environment(Accounts.self) private var accounts
    let provider: Provider
    let account: Accounts.Account?
    let signOut: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Avatar(provider: provider, size: 28)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(provider.name).font(Fonts.bodyStrong).foregroundStyle(Palette.text)
                    if let plan = account?.plan, account?.signedIn == true {
                        Text(plan).font(Fonts.small).foregroundStyle(Palette.text2)
                            .padding(.horizontal, 8).frame(height: 20)
                            .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                Text(line).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
                    .help(account.map { "Signed in through \($0.tool)" } ?? "")
            }
            Spacer(minLength: 12)
            if let a = account {
                if !a.installed {
                    Text("Not installed").font(Fonts.small).foregroundStyle(Palette.text2)
                } else if a.signedIn {
                    GhostButton(label: "Sign out", action: signOut)
                    SecondaryButton(label: "Switch") { accounts.signIn(provider) }
                } else {
                    PrimaryButton(label: "Sign in") { accounts.signIn(provider) }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var line: String {
        guard let a = account else { return "Checking…" }
        if !a.installed { return "Needs \(a.tool)" }
        guard a.signedIn else { return "Not signed in" }
        return a.email ?? "Signed in"
    }
}

// MARK: Our own controls for Settings: cards of rows, choice lists and a switch.

private struct Card<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }
}

private struct Choice: View {
    let title: String
    var subtitle: String?
    let selected: Bool
    var last = false
    let action: () -> Void
    @StateObject private var hover = Box(false)
    var body: some View {
        VStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                        if let subtitle { Text(subtitle).font(Fonts.small).foregroundStyle(Palette.text2) }
                    }
                    Spacer()
                    if selected { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.accent) }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(hover.value ? Palette.surface2 : .clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hover.value = $0 }
            if !last { Rectangle().fill(Palette.border).frame(height: 1) }
        }
    }
}

struct Switch: View {
    @Binding var on: Bool
    var body: some View {
        Button { on.toggle() } label: {
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule().fill(on ? Palette.accentFill : Palette.surface2).frame(width: 32, height: 20)
                Circle().fill(on ? Palette.onColor : Palette.text2).frame(width: 16, height: 16).padding(2)
            }
            .animation(.easeOut(duration: 0.15), value: on)
        }
        .buttonStyle(.plain)
    }
}

private struct SectionLabel: View {
    let text: String
    var body: some View { Text(text).font(Fonts.smallStrong).foregroundStyle(Palette.text2) }
}

private struct ModelsTab: View {
    @AppStorage("defaultModel") private var defaultModel = "sonnet"
    @AppStorage("defaultEffort") private var defaultEffort = "medium"

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionLabel(text: "Claude model for new sessions")
            Card {
                ForEach(Array(ModelChoice.claude.enumerated()), id: \.element.id) { i, m in
                    Choice(title: m.name, subtitle: m.hint, selected: defaultModel == m.id, last: i == ModelChoice.claude.count - 1) { defaultModel = m.id }
                }
            }
            SectionLabel(text: "Thinking")
            HStack(spacing: 0) {
                ForEach(ModelChoice.efforts, id: \.0) { id, name in
                    let on = defaultEffort == id
                    Button { defaultEffort = id } label: {
                        Text(name).font(Fonts.smallStrong).foregroundStyle(on ? Palette.text : Palette.text2)
                            .frame(maxWidth: .infinity).frame(height: 28)
                            .background(on ? Palette.bg : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2).background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
            Text("More thinking gives better answers, but is slower and uses more of your limit.")
                .font(Fonts.small).foregroundStyle(Palette.text2)
        }
        .padding(24)
    }
}

/// What every model should know about you, sent with every chat (Claude's "personal preferences",
/// ChatGPT's "custom instructions"). Project rules stay in the folder's CLAUDE.md / AGENTS.md.
private struct InstructionsTab: View {
    @AppStorage("instructions") private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionLabel(text: "How every model should work with you")
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("e.g. I’m a product designer. Keep answers short and plain.")
                        .font(Fonts.small).foregroundStyle(Palette.text3).padding(.horizontal, 12).padding(.vertical, 8)
                }
                TextEditor(text: $text)
                    .font(Fonts.small).foregroundStyle(Palette.text)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 8).padding(.vertical, 8)
            }
            .frame(height: 140)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.borderStrong))
            Text("Sent to Claude and GPT with every new or reopened chat.").font(Fonts.small).foregroundStyle(Palette.text2)
            SectionLabel(text: "Rules for all projects")
            Card {
                FileLink(title: "Claude’s CLAUDE.md", path: "~/.claude/CLAUDE.md", last: false)
                FileLink(title: "GPT’s AGENTS.md", path: "~/.codex/AGENTS.md", last: true)
            }
            Text("A project’s own CLAUDE.md or AGENTS.md, in its folder, adds to these.").font(Fonts.small).foregroundStyle(Palette.text3)
        }
        .padding(24)
    }
}

/// Opens a rules file in the default editor, making it first if it isn't there.
private struct FileLink: View {
    let title: String
    let path: String
    let last: Bool

    var body: some View {
        Button {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            if !FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: url.path, contents: Data())
            }
            NSWorkspace.shared.open(url)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "doc.text").font(.system(size: 12)).foregroundStyle(Palette.text2)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                    Text(path).font(Fonts.small).foregroundStyle(Palette.text2)
                }
                Spacer()
                Text("Edit").font(Fonts.smallStrong).foregroundStyle(Palette.accent)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .overlay(alignment: .bottom) { if !last { Rectangle().fill(Palette.border).frame(height: 1) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct PermissionsTab: View {
    @AppStorage("defaultAccess") private var defaultAccess = Access.ask.rawValue
    @AppStorage("allowFullAccess") private var allowFull = false
    @AppStorage("coverByItself") private var cover = false
    @AppStorage("teamCovers") private var teamCovers = true

    var body: some View {
        // Taller than the window.
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionLabel(text: "For new sessions, Claude can")
                Card {
                    let list = [Access.ask, .acceptEdits, .plan, .auto]
                    ForEach(Array(list.enumerated()), id: \.element) { i, a in
                        Choice(title: a.name, subtitle: a.hint, selected: defaultAccess == a.rawValue, last: i == list.count - 1) { defaultAccess = a.rawValue }
                    }
                }
                Card {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Allow Full access").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                            Text("Shows Full access in the message bar. The model never asks before acting.")
                                .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Switch(on: $allowFull)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }
                SectionLabel(text: "When a model can’t answer")
                Card {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Let the team pick it up").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                            Text("A teammate with the same role takes over, or the Lead does. The chat says so.")
                                .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Switch(on: $teamCovers)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    Rectangle().fill(Palette.border).frame(height: 1)
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Bring in a model that isn’t in the chat").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                            Text("When nobody here can take over, another model gets the chat so far. Off: you choose each time.")
                                .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Switch(on: $cover)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }
                Text("You can change this for any session from the message bar (⌘⇧M).").font(Fonts.small).foregroundStyle(Palette.text3)
            }
            .padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 24)
        }
        .padding(.top, 8)   // so rows don't slide right under the title
    }
}

private struct AppearanceTab: View {
    @AppStorage("appearance") private var appearance = "system"
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Card {
                let opts = [("system", "Match system"), ("light", "Light"), ("dark", "Dark")]
                ForEach(Array(opts.enumerated()), id: \.element.0) { i, o in
                    Choice(title: o.1, selected: appearance == o.0, last: i == opts.count - 1) { appearance = o.0 }
                }
            }
        }
        .padding(24)
        .onChange(of: appearance, initial: true) { _, v in Appearance.apply(v) }
    }
}

enum Appearance {
    static func apply(_ v: String) {
        NSApp.appearance = v == "light" ? NSAppearance(named: .aqua) : v == "dark" ? NSAppearance(named: .darkAqua) : nil
    }
}

private struct ShortcutsTab: View {
    private let items = [("New session", "⌘N"), ("Search sessions", "⌘K"), ("Show details", "⌘I"), ("Settings", "⌘,"),
                         ("Permissions", "⌘⇧M"), ("Model and thinking", "⌘⇧I"), ("Attach files", "⌘U"),
                         ("Send", "Return"), ("New line", "Shift-Return"), ("Stop", "esc")]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Card {
                ForEach(Array(items.enumerated()), id: \.element.0) { i, it in
                    HStack {
                        Text(it.0).font(Fonts.small).foregroundStyle(Palette.text)
                        Spacer()
                        Text(it.1).font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                            .padding(.horizontal, 8).frame(height: 24)
                            .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .padding(.horizontal, 16).frame(height: 40)
                    if i < items.count - 1 { Rectangle().fill(Palette.border).frame(height: 1) }
                }
            }
        }
        .padding(24)
    }
}
