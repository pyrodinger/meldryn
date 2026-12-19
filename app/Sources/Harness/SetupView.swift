import SwiftUI

struct SetupView: View {
    let close: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(Accounts.self) private var accounts
    @AppStorage("setupComplete") private var complete = false
    @StateObject private var phase = Box(Phase.connect)
    @AppStorage("gptModels") private var gpt = Data()
    @AppStorage("grokModels") private var grok = Data()
    @StateObject private var adding = Box(false)
    @StateObject private var chosen = Box<Provider?>(nil)
    @StateObject private var choices = Box<[Provider: String]>([:])
    @StateObject private var last = Box(ModelPreferences.followLast)
    @StateObject private var display = Box(UserDefaults.standard.string(forKey: "profileDisplayName") ?? "")
    @StateObject private var call = Box(UserDefaults.standard.string(forKey: "profileCallMe") ?? "")
    @StateObject private var access = Box(initialAccess())

    private enum Phase: Equatable {
        case connect, signingIn(Provider), pick, personalize
        var title: String {
            switch self {
            case .connect: "Connect a model"
            case .signingIn: "Finish signing in"
            case .pick: "Choose your first model"
            case .personalize: "Make Meldryn yours"
            }
        }
        var step: Int {
            switch self { case .connect, .signingIn: 1; case .pick: 2; case .personalize: 3 }
        }
    }

    static func shouldPresent(completed: Bool, hasChats: Bool, wake: Bool) -> Bool {
        !completed && !hasChats && !wake
    }

    private static func initialAccess() -> Access {
        guard let value = UserDefaults.standard.string(forKey: "defaultAccess") else { return .auto }
        switch Access(rawValue: value) {
        case .plan: return .plan
        case .auto: return .auto
        default: return .ask
        }
    }

    private var providers: [Provider] {
        let all: [Provider] = [.claude, .openai, .grok]
        if accounts.connected.isEmpty || adding.value || accounts.addingAccount { return all.filter { accounts.byProvider[$0]?.signedIn == false } }
        return accounts.connected
    }

    private var selected: String? {
        guard let p = chosen.value, accounts.connected.contains(p) else { return nil }
        return selection(p)
    }

    private func selection(_ p: Provider) -> String? {
        let choicesForProvider = ModelPreferences.options(p)
        if let explicit = choices.value[p] { return choicesForProvider.first { $0.id == explicit }?.id }
        return ModelPreferences.resolved(p)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !accounts.addingAccount {
                        HStack(spacing: 6) {
                            ForEach(1...3, id: \.self) { index in
                                Capsule().fill(index <= phase.value.step ? Palette.accent : Palette.borderStrong)
                                    .frame(width: 24, height: 4)
                            }
                            Spacer()
                            Text("\(phase.value.step) of 3").font(Fonts.small).foregroundStyle(Palette.text2)
                        }
                        .frame(height: 16)
                    }
                    Text(phase.value.title)
                        .font(.custom("Geist", size: 24).weight(.medium))
                        .frame(height: 28).accessibilityAddTraits(.isHeader)
                    switch phase.value {
                    case .connect: connections
                    case let .signingIn(provider): signIn(provider)
                    case .pick: firstModel.id([gpt, grok])
                    case .personalize: personalize
                    }
                }
                .frame(maxWidth: 500).padding(24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
        .font(Fonts.panel).foregroundStyle(Palette.text).background(Palette.bg)
        .onDisappear { accounts.addingAccount = false }
        .onExitCommand {
            switch phase.value {
            case .connect: complete = true; close()
            case .signingIn, .pick: phase.value = .connect
            case .personalize: phase.value = .pick
            }
        }
        .onAppear {
            if !accounts.addingAccount { Telemetry.record(.setupStarted) }
            if !accounts.loading { accounts.refresh() }
        }
        .onChange(of: accounts.connected, initial: true) { _, connected in
            if case let .signingIn(p) = phase.value, connected.contains(p) {
                if accounts.addingAccount { close() } else { pick(p) }
            }
            else if phase.value.step > 1, !connected.contains(where: { $0 == chosen.value }) {
                chosen.value = connected.first
                phase.value = connected.isEmpty ? .connect : .pick
            } else if connected.count == ModelPreferences.providers.count { adding.value = false }
        }
    }

    private func options<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 2, content: content)
            .padding(5)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border))
    }

    private var connections: some View {
        Group {
            if !accounts.addingAccount && !adding.value { SharingInvitation() }
            Text(accounts.addingAccount ? (providers.isEmpty && !accounts.loading ? "All accounts are connected." : "Choose an account to add.") : "Choose one to start. You can add others later.")
                .foregroundStyle(Palette.text2).frame(minHeight: 20)
            if providers.isEmpty && accounts.loading { ProgressView().controlSize(.small) }
            if !providers.isEmpty {
                options {
                    ForEach(providers, id: \.self) { p in
                        if let account = accounts.byProvider[p] {
                            HStack(spacing: 12) {
                                identity(p, detail: account.signedIn ? account.email ?? "Signed in" : p.tool)
                                Spacer(minLength: 0)
                                if account.signedIn {
                                    Button("Continue") { pick(p) }
                                } else if account.installed {
                                    Button("Sign in") {
                                        phase.value = .signingIn(p)
                                        accounts.signIn(p)
                                    }
                                } else {
                                    Button("Install") { NSWorkspace.shared.open(installURL(p)) }
                                        .help("Open \(p.tool) installation instructions")
                                }
                            }
                            .buttonStyle(SetupButton(.secondary))
                            .padding(.horizontal, 14).frame(height: 68)
                            if p != providers.last { Rectangle().fill(Palette.border).frame(height: 1) }
                        }
                    }
                }
            }
            if !accounts.addingAccount && !adding.value && !accounts.connected.isEmpty && accounts.connected.count < ModelPreferences.providers.count {
                Button("Add account…") { adding.value = true }.buttonStyle(SetupButton(.link))
            }
            HStack {
                if accounts.addingAccount {
                    Button("Done", action: close)
                } else if adding.value && !accounts.connected.isEmpty {
                    Button("Back") { adding.value = false }
                } else {
                    Button(complete ? "Close" : "Set up later") { complete = true; close() }
                }
                Spacer()
                checkAgain.buttonStyle(SetupButton(.link))
                    .help("Have an API key? Set it up in the provider’s own tool, then check again.")
            }
            .buttonStyle(SetupButton(.quiet))
        }
    }

    private var checkAgain: some View {
        Button(accounts.loading ? "Checking…" : "Check again") { accounts.refresh() }
            .disabled(accounts.loading)
    }

    private func signIn(_ p: Provider) -> some View {
        Group {
            options {
                HStack(spacing: 12) {
                    identity(p, detail: "Waiting for \(p.tool)…")
                    Spacer(minLength: 0)
                    Button("Retry") { accounts.signIn(p) }.buttonStyle(SetupButton(.secondary))
                }
                .padding(.horizontal, 14).frame(height: 68)
            }
            Text("Finish in the window that opened, then come back here.")
                .foregroundStyle(Palette.text2).frame(minHeight: 20)
            HStack {
                Button("Back") { phase.value = .connect }.buttonStyle(SetupButton(.quiet))
                Spacer()
                checkAgain.buttonStyle(SetupButton(.primary))
            }
        }
    }

    private func identity(_ p: Provider, detail: String) -> some View {
        HStack(spacing: 12) {
            Avatar(provider: p, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.agent).font(Fonts.bodyStrong).frame(height: 20)
                Text(detail).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1).frame(height: 16)
            }
        }
    }

    private func installURL(_ p: Provider) -> URL {
        switch p {
        case .claude: URL(string: "https://docs.anthropic.com/claude-code")!
        case .openai: URL(string: "https://github.com/openai/codex#quickstart")!
        case .grok: URL(string: "https://docs.grok.com/build/agents-window/help/getting-started/install#how-do-i-install-the-grok-build-tui")!
        }
    }

    private func pick(_ p: Provider) {
        chosen.value = p
        adding.value = false
        phase.value = .pick
    }

    private var firstModel: some View {
        Group {
            options {
                ForEach(accounts.connected, id: \.self) { p in
                    let active = chosen.value == p
                    Button { chosen.value = p } label: {
                        HStack(spacing: 12) {
                            identity(p, detail: detail(p))
                            Spacer(minLength: 0)
                            if active {
                                Image(systemName: "checkmark").font(.system(size: 11, weight: .medium))
                                    .frame(width: 16, height: 16).foregroundStyle(Palette.accent)
                            }
                        }
                        .padding(.horizontal, 14).frame(height: 68)
                        .background(active ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            HStack {
                if accounts.connected.count < ModelPreferences.providers.count {
                    Button("Add account…") { adding.value = true; phase.value = .connect }
                        .buttonStyle(SetupButton(.link))
                }
                Spacer()
                if let provider = chosen.value {
                    ActionPopover(width: 250) {
                        Text("Change model").font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                            .padding(.horizontal, 4).frame(height: 28)
                    } content: { close in
                        let items = ModelPreferences.options(provider)
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(items) { item in
                                    MenuItem(title: item.name, checked: selection(provider) == item.id) {
                                        choices.value[provider] = item.id
                                        close()
                                    }
                                }
                            }
                        }.frame(height: min(CGFloat(items.count) * 34, 320))
                    }
                }
            }
            Toggle("Start new chats with the last model used", isOn: $last.value)
                .toggleStyle(SetupSwitch())
            HStack {
                Button("Back") { phase.value = .connect }.buttonStyle(SetupButton(.quiet))
                Spacer()
                Button("Continue") { phase.value = .personalize }
                    .buttonStyle(SetupButton(.primary)).disabled(selected == nil)
            }
        }
    }

    private func detail(_ p: Provider) -> String {
        let items = ModelPreferences.options(p)
        guard let item = items.first(where: { $0.id == selection(p) }) else { return "Choose a model" }
        let prefix = p.agent + " "
        let name = item.name.hasPrefix(prefix) ? String(item.name.dropFirst(prefix.count)) : item.name
        return name + (item.id == ModelPreferences.latest(in: items, provider: p)?.id ? "   ·   Latest available" : "")
    }

    private var namesValid: Bool {
        [display.value, call.value].allSatisfy { $0.count <= 80 && $0.rangeOfCharacter(from: .controlCharacters) == nil }
    }

    private var personalize: some View {
        Group {
            HStack(spacing: 16) {
                ProfileAvatar(size: 52)
                VStack(spacing: 8) {
                    nameField("Display name", $display.value)
                    nameField("What should models call you?", $call.value)
                }
            }
            if !namesValid { Text("Use up to 80 characters per name.").font(Fonts.small).foregroundStyle(Palette.red) }
            VStack(alignment: .leading, spacing: 8) {
                Text("Permissions").font(Fonts.panel.weight(.medium)).frame(height: 20)
                HStack(spacing: 6) {
                    ForEach([Access.auto, .ask, .plan], id: \.self) { option in
                        let active = option == access.value
                        Button(option == .ask ? "Ask first" : option.name) { access.value = option }
                            .buttonStyle(SetupButton(active ? .selected : .quiet))
                            .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
                Text(access.value == .auto ? "Auto asks before risky actions. You can remember a choice when asked." : access.value.hint)
                    .font(Fonts.small).foregroundStyle(Palette.text2).frame(minHeight: 16)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(13)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border))
            HStack {
                Button("Back") { phase.value = .pick }.buttonStyle(SetupButton(.quiet))
                Spacer()
                Button("Start chatting", action: finish)
                    .buttonStyle(SetupButton(.primary)).disabled(!namesValid || selected == nil)
            }
        }
    }

    private func nameField(_ label: String, _ text: Binding<String>) -> some View {
        TextField(label, text: text, prompt: Text(label).foregroundColor(Palette.text3))
            .accessibilityLabel(label).textFieldStyle(.plain).padding(.horizontal, 13)
            .frame(height: 38).background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border))
    }

    private func finish() {
        guard namesValid, let id = selected else { return }
        let defaults = UserDefaults.standard
        let name = display.value.trimmingCharacters(in: .whitespacesAndNewlines)
        defaults.set(name.isEmpty ? nil : name, forKey: "profileDisplayName")
        defaults.set(call.value.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "profileCallMe")
        defaults.set(access.value.rawValue, forKey: "defaultAccess")
        ModelPreferences.followLast = last.value
        ModelPreferences.last = id
        model.defaultModel = id
        let chat = model.newSession()
        if !chat.hasDraft && chat.messages.isEmpty && !chat.isWorking && chat.queued.isEmpty {
            model.setModel(chat, model: id, effort: ModelPreferences.supportedEffort(id))
            model.setAccess(chat, access.value)
        }
        Telemetry.record(.setupCompleted)
        complete = true
        close()
    }
}

private struct SetupButton: ButtonStyle {
    enum Kind { case quiet, link, primary, secondary, selected }
    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }

    private var ink: Color {
        switch kind {
        case .primary: Palette.onColor
        case .secondary: Palette.text
        case .quiet: Palette.text2
        case .selected, .link: Palette.accent
        }
    }
    private var fill: Color {
        switch kind {
        case .primary: Palette.accentFill
        case .secondary: Palette.surface2
        case .selected: Palette.accentSoft
        default: .clear
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Fonts.smallStrong).foregroundStyle(ink)
            .padding(.horizontal, kind == .quiet || kind == .link ? 4 : 10)
            .frame(height: 28)
            .background(fill, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private struct SetupSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 10) {
                configuration.label.font(Fonts.panel.weight(.medium))
                Spacer()
                Capsule().fill(configuration.isOn ? Palette.accentFill : Palette.borderStrong)
                    .frame(width: 32, height: 18)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(Palette.onColor).frame(width: 14, height: 14).padding(2)
                    }
            }
            .padding(.horizontal, 12).frame(height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

struct FirstChatStarters: View {
    let session: Session
    private let starters = [
        ("Review this folder", "folder", "Review this folder without changing anything. Summarize what’s here and what needs attention."),
        ("Make a plan", "doc", "Help me make a plan for "),
        ("Compare two ideas", "person.2", "Compare these two ideas and explain the trade-offs.\n\n1. \n2. ")
    ]
    @StateObject private var hovered = Box<String?>(nil)

    var body: some View {
        VStack(spacing: 4) {
            ForEach(starters, id: \.0) { title, icon, text in
                Button {
                    guard !session.hasDraft, session.messages.isEmpty else { return }
                    NotificationCenter.default.post(name: .fillComposer, object: text)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: icon).font(.system(size: 12)).frame(width: 16, height: 16)
                        Text(title).font(Fonts.panel)
                    }
                    .foregroundStyle(Palette.text2).padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, alignment: .leading).frame(height: 34)
                    .background(hovered.value == title ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).onHover { hovering in hovered.value = hovering ? title : nil }
            }
        }
        .frame(maxWidth: 680).padding(.horizontal, 24).padding(.top, 16)
    }
}
