import SwiftUI

struct SettingsView: View {
    let close: () -> Void
    let setup: () -> Void
    @AppStorage("settingsTab") private var tab = "accounts"
    @AppStorage("profileDisplayName") private var name = UserProfile.fallback
    @Environment(AppModel.self) private var model
    @Environment(Accounts.self) private var accounts
    private var destination: String { ["instructions", "memory", "native"].contains(tab) ? "about" : tab }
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
                    .padding(8).background(tab == "profile" ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).help("Edit profile").accessibilityLabel("Edit profile, \(name)")
            }
            .padding(12).frame(width: 198).background(Palette.sidebar)
            Rectangle().fill(Palette.border).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(tab == "profile" ? "Profile" : sections.first { $0.0 == destination }?.1 ?? "Accounts")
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

    @ViewBuilder private var content: some View {
        switch tab {
        case "profile": ProfileEditor()
        case "models": ModelsTab(setup: addAccount)
        case "instructions", "memory", "native":
            VStack(spacing: 0) {
                Picker("About you", selection: $tab) {
                    Text("Instructions").tag("instructions")
                    Text("Shared memory").tag("memory")
                    Text("Model memory").tag("native")
                }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 24).padding(.top, 16)
                if tab == "instructions" { ScrollView { InstructionsTab() } }
                else { MemoryTab(nativeOnly: tab == "native") }
            }
        case "permissions": PermissionsTab()
        case "connections": ScrollView { GrokBotsCard().padding(24) }
        case "appearance": AppearanceTab()
        case "accessibility": AccessibilityTab()
        case "notifications": NotificationPreferencesTab()
        case "shortcuts": ScrollView { ShortcutsTab() }
        case "updates":
            VStack(alignment: .leading, spacing: 0) {
                UpdatesTab()
                Link("What’s new ↗", destination: URL(string: "https://github.com/pyrodinger/meldryn/releases")!)
                    .font(Fonts.smallStrong).padding(.leading, 24)
            }
        case "data": StorageTab(close: close)
        case "help":
            VStack(alignment: .leading, spacing: 16) {
                SectionLabel(text: "Meldryn \(Updates.current)")
                SecondaryButton(label: "Run setup", icon: "wand.and.stars", action: setup)
                SecondaryButton(label: "Report a problem…", icon: "exclamationmark.bubble") {
                    model.reportProblem()
                }
                Link("Open guide ↗", destination: URL(string: "https://github.com/pyrodinger/meldryn#readme")!)
                    .font(Fonts.smallStrong)
            }.padding(24)
        default: AccountsTab(setup: addAccount)
        }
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
                Menu {
                    Button("Switch account…") { accounts.signIn(provider) }
                    Button("Sign out…", role: .destructive, action: signOut)
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(Palette.text2).frame(width: 24, height: 24)
                }
                .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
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
            Capsule().fill(Palette.borderStrong).frame(width: width, height: 4)
                .overlay(alignment: .leading) {
                    Capsule().fill(Palette.text2).frame(width: width * CGFloat(left) / 100)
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
    var body: some View { Text(text).font(Fonts.smallStrong).foregroundStyle(Palette.text2) }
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
                SectionLabel(text: "New chats")
                SettingsCard {
                    let list = [Access.ask, .acceptEdits, .plan, .auto]
                    ForEach(Array(list.enumerated()), id: \.element) { i, a in
                        Choice(title: a.name, subtitle: a.hint, selected: defaultAccess == a.rawValue, last: i == list.count - 1) { defaultAccess = a.rawValue }
                    }
                }
                SettingsCard {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Allow Full access").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                            Text("Skips tool approvals. Grok Bot sends still ask.")
                                .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Switch(on: $allowFull).accessibilityLabel("Show Full access")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }
                SavedRulesView()
                SectionLabel(text: "When a model can’t answer")
                SettingsCard {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Let the team pick it up").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                            Text("A teammate with the same role takes over, or the Lead does. The chat says so.")
                                .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Switch(on: $teamCovers).accessibilityLabel("Let the team pick it up")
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
                        Switch(on: $cover).accessibilityLabel("Invite a model automatically")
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
            SettingsCard {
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
    private let items = [("New chat", "⌘N"), ("Search chats", "⌘K"), ("Find in chat", "⌘F"),
                         ("Quick actions", "⇧⌘P"), ("Recent chats", "⌃Tab"), ("Show details", "⌘I"), ("Settings", "⌘,"),
                         ("Expand editor", "⇧⌘E"), ("Previous or next prompt in chat", "⌥↑ / ⌥↓"),
                         ("Top or latest in chat", "⌘↑ / ⌘↓"), ("Terminal", "⌃\u{60}"), ("Browser", "⇧⌘B"),
                         ("Chat text size", "⌘− / ⌘+"), ("Reset size", "⌘0"),
                         ("Permissions", "⌘⇧M"), ("Model and thinking", "⌘⇧I"), ("Attach files", "⌘U"),
                         ("Send", "Return"), ("New line", "Shift-Return"), ("Back or stop", "Esc")]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsCard {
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
