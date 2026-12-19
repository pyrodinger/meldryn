import SwiftUI

struct SettingsView: View {
    let close: () -> Void
    let setup: () -> Void
    @AppStorage("settingsTab") private var tab = "accounts"
    @AppStorage("profileDisplayName") private var name = UserProfile.fallback
    @Environment(AppModel.self) private var model
    @Environment(Accounts.self) private var accounts
    private var destination: String { ["profile", "instructions", "memory", "native"].contains(tab) ? "about" : tab }
    private func addAccount() {
        accounts.addingAccount = true
        setup()
    }
    private let sections = [
        ("accounts", "Accounts", "person"), ("models", "Models", "cpu"),
        ("permissions", "Permissions", "shield"), ("about", "About you", "text.alignleft"),
        ("connections", "Connections", "link"), ("appearance", "Appearance", "circle.lefthalf.filled"),
        ("accessibility", "Accessibility", "accessibility"), ("notifications", "Notifications", "bell"),
        ("shortcuts", "Shortcuts", "keyboard"), ("data", "Storage & data", "internaldrive"),
        ("privacy", "Privacy", "hand.raised"),
        ("updates", "Updates", "arrow.down.circle"), ("help", "Help & setup", "questionmark.circle")
    ]

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 8) {
                Text("Settings").font(Fonts.bodyStrong)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 10).frame(height: 32).padding(.top, 6)
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(sections, id: \.0) { id, title, icon in
                                Button { tab = id == "about" ? "instructions" : id } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: icon).font(.system(size: 12)).frame(width: 16)
                                        Text(title).font(destination == id ? Fonts.panel.weight(.medium) : Fonts.panel)
                                        Spacer()
                                    }
                                    .foregroundStyle(destination == id ? Palette.text : Palette.text2)
                                    .padding(.horizontal, 10).frame(height: 34)
                                    .background(destination == id ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                                }.buttonStyle(.plain).id(id)
                                .accessibilityAddTraits(destination == id ? .isSelected : [])
                            }
                        }
                    }
                    .onChange(of: destination, initial: true) { _, id in scroll.scrollTo(id) }
                }
                Button { tab = "profile" } label: {
                    HStack(spacing: 10) {
                        ProfileAvatar(size: 26)
                        Text(name).lineLimit(1).font(Fonts.panel.weight(.medium))
                        Spacer()
                    }
                    .padding(8)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).help("Edit profile").accessibilityLabel("Edit profile, \(name)")
            }
            .padding(12).frame(width: 198).background(Palette.sidebar)
            Rectangle().fill(Palette.border).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(sections.first { $0.0 == destination }?.1 ?? "Accounts")
                        .font(Font.custom("Geist", size: 18).weight(.medium)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(action: close) {
                        Image(systemName: "xmark").font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Palette.text2).frame(width: 28, height: 28).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Close settings").help("Close settings").keyboardShortcut(.cancelAction)
                }.padding(.horizontal, 26).padding(.top, 22)
                content.id(tab).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }.background(Palette.bg)
        }
        .frame(width: 870, height: 560)
        .foregroundStyle(Palette.text)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Palette.borderStrong))
        .shadow(color: .black.opacity(0.22), radius: 22, y: 10)
        .onExitCommand(perform: close)
    }

    private var aboutTabs: some View {
        ChoiceTabs(options: [("Profile", "profile"), ("Instructions", "instructions"), ("Memory", "memory"), ("Model memory", "native")], selected: tab) {
            tab = $0
        }
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case "profile":
            VStack(alignment: .leading, spacing: 0) {
                aboutTabs.padding(.horizontal, 26).padding(.top, 16)
                ProfileEditor()
            }
        case "models": ModelsTab(setup: addAccount)
        case "instructions":
            VStack(alignment: .leading, spacing: 0) {
                aboutTabs.padding(.horizontal, 26).padding(.top, 16)
                ScrollView { InstructionsTab() }
            }
        case "memory", "native":
            MemoryTab(nativeOnly: tab == "native", tabs: AnyView(aboutTabs))
        case "permissions": PermissionsTab()
        case "connections": ScrollView { GrokBotsCard().padding(24) }
        case "appearance": AppearanceTab()
        case "accessibility": AccessibilityTab()
        case "notifications": NotificationPreferencesTab()
        case "shortcuts": ShortcutsTab()
        case "updates": UpdatesTab()
        case "data": StorageTab()
        case "privacy":
            ScrollView {
                PrivacyPreferencesView().padding(.horizontal, 26).padding(.vertical, 18)
            }
        case "help":
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    SectionLabel(text: "Getting started")
                    SettingsCard {
                        helpRow("Run setup again", "Reconnect a provider or choose your first model.", "Open setup", setup)
                        Rectangle().fill(Palette.border).frame(height: 1)
                        helpRow("Keyboard shortcuts", "Search the available commands.", "View") { tab = "shortcuts" }
                        Rectangle().fill(Palette.border).frame(height: 1)
                        helpRow("Understand permissions", "See what each teammate can do on your Mac.", "View") {
                            UserDefaults.standard.set("defaults", forKey: "permissionsTab")
                            tab = "permissions"
                        }
                    }
                    SectionLabel(text: "Troubleshooting")
                    SettingsCard {
                        helpRow("Check connections", "See which accounts are signed in.", "Check") { tab = "accounts" }
                        Rectangle().fill(Palette.border).frame(height: 1)
                        helpRow("Send feedback", "Report a bug, suggest an idea or save a diagnostic report.", "Open") {
                            model.reportProblem()
                        }
                    }
                    HStack {
                        Text("Meldryn \(Updates.current)").font(Fonts.small).foregroundStyle(Palette.text2)
                        Spacer()
                        Link("Open guide ↗", destination: URL(string: "https://github.com/pyrodinger/meldryn#readme")!)
                            .buttonStyle(QuietActionStyle())
                    }
                }.padding(.horizontal, 26).padding(.vertical, 18)
            }
        default: AccountsTab(setup: addAccount)
        }
    }

    private func helpRow(_ title: String, _ detail: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PreferenceRow(title: title, detail: detail) {
                Text(label).font(Fonts.small).foregroundStyle(label == "View" ? Palette.accent : Palette.text2)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct AccountsTab: View {
    let setup: () -> Void
    @Environment(Accounts.self) private var accounts
    @Environment(AppModel.self) private var model
    @StateObject private var confirm = Box<Provider?>(nil)
    private var updated: Date? {
        accounts.connected.compactMap { provider -> Date? in
            let usage = model.usage(for: provider)
            return UsagePanel.tightest(usage) == nil ? nil : usage?.at
        }.min()
    }

    var body: some View {
        let signedIn = accounts.connected
        let canAdd = signedIn.count < ModelPreferences.providers.count
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !signedIn.isEmpty {
                    HStack {
                        Text("Signed in")
                        Spacer()
                        if updated != nil { Text("Plan left").padding(.trailing, 56) }
                    }
                    .foregroundStyle(Palette.text2).padding(.horizontal, 14).frame(height: 22)
                    SettingsCard {
                        VStack(spacing: 0) {
                            ForEach(signedIn, id: \.self) { p in
                                if let account = accounts.byProvider[p] {
                                    AccountRow(provider: p, account: account) { confirm.value = p }
                                    if p != signedIn.last { Rectangle().fill(Palette.border).frame(height: 1) }
                                }
                            }
                        }.padding(3)
                    }
                }
                HStack(spacing: 12) {
                    if canAdd {
                        Button(action: setup) {
                            Text("Add account…").font(Fonts.smallStrong)
                                .padding(.horizontal, 10).frame(height: 28)
                                .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 7))
                        }.buttonStyle(.plain)
                        Spacer()
                    }
                    if accounts.loading {
                        ProgressView().controlSize(.small)
                    } else if let updated {
                        TimelineView(.periodic(from: updated, by: 60)) { tick in
                            Text(tick.date.timeIntervalSince(updated) < 60 ? "Updated just now" :
                                    "Updated \(updated.formatted(.relative(presentation: .named)))")
                                .foregroundStyle(Palette.text2)
                        }
                    }
                    if !canAdd { Spacer() }
                    Button("Refresh") {
                        accounts.refresh()
                        model.refreshLimits(force: true)
                    }.buttonStyle(.plain).foregroundStyle(Palette.accent).disabled(accounts.loading)
                }.frame(height: 28)
            }
            .font(Fonts.small).padding(.horizontal, 26).padding(.vertical, 18)
        }
        .onAppear { if !accounts.loading { accounts.refresh() } }
        .confirmationDialog("Sign out of \(confirm.value?.name ?? "")?", isPresented: Binding(
            get: { confirm.value != nil }, set: { if !$0 { confirm.value = nil } }
        ), titleVisibility: .visible, presenting: confirm.value) { provider in
            Button("Sign out", role: .destructive) { accounts.signOut(provider) }
        } message: { provider in
            Text("This signs you out of \(provider.tool) in Terminal too. Your chats stay on this Mac.")
        }
    }
}

private struct AccountRow: View {
    let provider: Provider
    let account: Accounts.Account
    let signOut: () -> Void
    @Environment(Accounts.self) private var accounts
    @Environment(AppModel.self) private var model
    @StateObject private var expanded = Box(false)

    var body: some View {
        let usage = model.usage(for: provider)
        let available = UsagePanel.tightest(usage) != nil
        let open = expanded.value && available
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { expanded.value.toggle() } label: {
                    HStack(spacing: 10) {
                        Avatar(provider: provider, size: 24)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(provider.name).font(Fonts.bodyStrong).fixedSize()
                                if let plan = account.plan {
                                    Text(plan).lineLimit(1).foregroundStyle(Palette.text2)
                                }
                            }
                            if let email = account.email {
                                Text(email).lineLimit(1).truncationMode(.middle).foregroundStyle(Palette.text2)
                            }
                        }
                        Spacer(minLength: 8)
                        if available { PlanRemaining(usage: usage, width: 82) }
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .medium)).foregroundStyle(Palette.text2)
                            .opacity(available ? 1 : 0).frame(width: 10)
                    }.frame(height: 68).contentShape(Rectangle())
                }
                .buttonStyle(.plain).allowsHitTesting(available)
                .accessibilityHint(available ? (open ? "Hide plan details" : "Show plan details") : "")
                ActionPopover(width: 190) {
                    Image(systemName: "ellipsis").foregroundStyle(Palette.text2).frame(width: 24, height: 24)
                } content: { close in
                    MenuItem(icon: "arrow.left.arrow.right", title: "Switch account…") { close(); accounts.signIn(provider) }
                    MenuItem(icon: "rectangle.portrait.and.arrow.right", title: "Sign out…", red: true) { close(); signOut() }
                }
                .accessibilityLabel("\(provider.name) account options")
            }
            .padding(.horizontal, 14)
            .background(open ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
            if open, let usage {
                VStack(spacing: 0) {
                    if let value = usage.fiveHour, value.isFinite { window("5 hours", value, usage.fiveHourResets) }
                    if let value = usage.weekly, value.isFinite { window("Weekly", value, usage.weeklyResets) }
                }.padding(.vertical, 5).padding(.leading, 48).padding(.trailing, 50)
            }
        }.font(Fonts.small)
    }

    private func window(_ name: String, _ used: Double, _ reset: Date?) -> some View {
        let left = Int(((1 - min(1, max(0, used))) * 100).rounded())
        return HStack(spacing: 12) {
            Text(name).frame(width: 82, alignment: .leading)
            RemainingBar(left: left, width: 128)
            Spacer()
            if let reset {
                Text("Resets \(reset.formatted(date: .abbreviated, time: .shortened))")
                    .font(Fonts.small).foregroundStyle(Palette.text2)
            }
        }
        .font(Fonts.panel).frame(height: 34)
        .accessibilityElement(children: .combine)
    }
}

struct PlanRemaining: View {
    let usage: Usage?
    let width: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            if let (left, period) = UsagePanel.tightest(usage) {
                if usage?.stale() == true {
                    Image(systemName: "clock").font(.system(size: 10))
                        .help("Last reported").accessibilityLabel("Last reported")
                }
                Text(period == "weekly" ? "Week" : "5h")
                RemainingBar(left: left, width: width)
            } else {
                Text("Unavailable")
            }
        }
        .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize()
        .accessibilityElement(children: .combine)
    }
}

private struct RemainingBar: View {
    let left: Int
    let width: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            if width > 0 {
                Capsule().fill(Palette.borderStrong).frame(width: width, height: 4)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Palette.text2).frame(width: width * CGFloat(left) / 100)
                    }
            }
            Text("\(left)%").font(Fonts.panel).monospacedDigit().foregroundStyle(Palette.text)
                .frame(width: 36, alignment: .trailing).accessibilityLabel("\(left)% left")
        }
    }
}

// MARK: Our own controls for Settings: cards of rows, choice lists and a switch.

struct SettingsCard<Content: View>: View {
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
            .animation(Motion.follow, value: on)
        }
        .buttonStyle(.plain)
        .accessibilityValue(on ? "On" : "Off")
    }
}

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text).font(Fonts.bodyStrong).foregroundStyle(Palette.text).frame(minHeight: 22)
            .accessibilityAddTraits(.isHeader)
    }
}

/// What every model should know about you, sent with every chat (Claude's "personal preferences",
/// ChatGPT's "custom instructions"). Project rules stay in the folder's CLAUDE.md / AGENTS.md.
private struct InstructionsTab: View {
    @AppStorage("instructions") private var text = ""
    @Environment(Accounts.self) private var accounts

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
            Text("Shared with every model in new or reopened chats.").font(Fonts.small).foregroundStyle(Palette.text2)
            if accounts.connected.contains(.claude) || accounts.connected.contains(.openai) {
                SectionLabel(text: "Rules for all projects")
                SettingsCard {
                    if accounts.connected.contains(.claude) {
                        FileLink(title: "Claude’s CLAUDE.md", path: "~/.claude/CLAUDE.md", last: !accounts.connected.contains(.openai))
                    }
                    if accounts.connected.contains(.openai) {
                        FileLink(title: "GPT’s AGENTS.md", path: "~/.codex/AGENTS.md", last: true)
                    }
                }
            }
        }
        .padding(.horizontal, 26).padding(.vertical, 18)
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
    @AppStorage("permissionsTab") private var page = "defaults"
    @AppStorage("defaultAccess") private var defaultAccess = Access.ask.rawValue
    @AppStorage("coverByItself") private var cover = false
    @AppStorage("teamCovers") private var teamCovers = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ChoiceTabs(options: [("Defaults", "defaults"), ("Saved rules", "saved")], selected: page) {
                page = $0
            }.padding(.horizontal, 26).padding(.top, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if page == "saved" {
                        SavedRulesView()
                    } else {
                        PermissionDefaults()
                        SectionLabel(text: "New chats")
                        SettingsCard {
                            let list = [Access.ask, .acceptEdits, .plan, .auto]
                            ForEach(Array(list.enumerated()), id: \.element) { i, access in
                                Choice(title: access.name, subtitle: access.hint, selected: defaultAccess == access.rawValue,
                                       last: i == list.count - 1) { defaultAccess = access.rawValue }
                            }
                        }
                        SectionLabel(text: "When a model can’t answer")
                        SettingsCard {
                            PreferenceSwitch(title: "Let the team pick it up", detail: "A teammate with the same role or the Lead can take over.", on: $teamCovers)
                            Rectangle().fill(Palette.border).frame(height: 1)
                            PreferenceSwitch(title: "Bring in a model that isn’t in the chat",
                                             detail: "If nobody can take over, share this chat with another model automatically.", on: $cover)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 26).padding(.vertical, 16)
            }.id(page)
        }
    }
}

private struct AppearanceTab: View {
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("rememberPanels") private var rememberPanels = true
    @AppStorage("reduceMotion") private var motion = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsCard {
                    PreferenceRow(title: "Theme") {
                        ChoiceButton(label: "Theme", options: [("Match system", "system"), ("Light", "light"), ("Dark", "dark")],
                                     selected: appearance, menuWidth: 176) { appearance = $0 }
                    }
                    Rectangle().fill(Palette.border).frame(height: 1)
                    TextSizeRow()
                    Rectangle().fill(Palette.border).frame(height: 1)
                    PreferenceSwitch(title: "Remember panel widths and tabs", detail: "Restore the workspace for each chat.", on: $rememberPanels)
                    Rectangle().fill(Palette.border).frame(height: 1)
                    PreferenceRow(title: "Reduce motion") {
                        ChoiceButton(label: "Reduce motion", options: [("Match system", false), ("Always", true)],
                                     selected: motion, menuWidth: 176) { motion = $0 }
                    }
                }
                SectionLabel(text: "Notifications")
                NotificationChoices()
            }.padding(.horizontal, 26).padding(.vertical, 18)
        }.onChange(of: appearance, initial: true) { _, v in Appearance.apply(v) }
    }
}

enum Appearance {
    static func apply(_ v: String) {
        NSApp.appearance = v == "light" ? NSAppearance(named: .aqua) : v == "dark" ? NSAppearance(named: .darkAqua) : nil
    }
}

private struct ShortcutsTab: View {
    @StateObject private var query = Box("")
    private let groups: [(String, [(String, String)])] = [
        ("Conversations", [
            ("Search all chats", "⌘ K"), ("Find in chat", "⌘ F"), ("Recent chats", "Control Tab"),
            ("Previous or next prompt", "Option ↑ / ↓"), ("Start or end of chat", "Command ↑ / ↓"),
            ("Back to reading or stop", "Esc"), ("Expand message bar", "Shift ⌘ E"), ("Toggle focus mode", "Shift ⌘ F")
        ]),
        ("Workspace", [
            ("New chat", "⌘ N"), ("Quick actions", "Shift ⌘ P"), ("Show details", "⌘ I"),
            ("Show or hide sidebar", "Control ⌘ S"), ("Settings", "⌘ ,"), ("Terminal", "Control \u{60}"),
            ("Browser", "Shift ⌘ B"), ("Chat text size", "⌘ − / ⌘ +"), ("Reset size", "⌘ 0")
        ]),
        ("Message bar", [
            ("Permissions", "Shift ⌘ M"), ("Model and thinking", "Shift ⌘ I"), ("Attach files", "⌘ U"),
            ("Send", "Return"), ("New line", "Shift Return")
        ])
    ]

    var body: some View {
        let term = query.value.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 16) {
            TextField("Search shortcuts", text: $query.value).textFieldStyle(.plain).font(Fonts.panel)
                .padding(.horizontal, 12).frame(height: 36)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.borderStrong))
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(groups, id: \.0) { title, items in
                        let matches = items.filter { term.isEmpty || ($0.0 + " " + $0.1).localizedCaseInsensitiveContains(term) }
                        if !matches.isEmpty {
                            Text(title).font(Fonts.panel).foregroundStyle(Palette.text2)
                            SettingsCard {
                                ForEach(matches, id: \.0) { name, key in
                                    HStack {
                                        Text(name).font(Fonts.panel).foregroundStyle(Palette.text)
                                        Spacer()
                                        Text(key).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                                            .padding(.horizontal, 8).frame(height: 28)
                                            .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 6))
                                    }.padding(.horizontal, 16).frame(height: 44)
                                }
                            }
                            if title == "Conversations" {
                                Text("Navigation keys apply when the conversation has focus. Text fields keep their usual editing shortcuts.")
                                    .font(Fonts.small).foregroundStyle(Palette.text2)
                            }
                        }
                    }
                    if !term.isEmpty && !groups.contains(where: { $0.1.contains { ($0.0 + " " + $0.1).localizedCaseInsensitiveContains(term) } }) {
                        Text("No matching shortcuts").font(Fonts.panel).foregroundStyle(Palette.text2)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(.horizontal, 26).padding(.vertical, 18)
    }
}
