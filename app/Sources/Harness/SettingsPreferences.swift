import SwiftUI
import UniformTypeIdentifiers

struct ModelsTab: View {
    let setup: () -> Void
    @Environment(Accounts.self) private var accounts
    @AppStorage("followLast") private var followLast = true
    @AppStorage("defaultModel") private var fixed = "sonnet"
    @AppStorage("gptModels") private var gpt = Data()
    @AppStorage("grokModels") private var grok = Data()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if accounts.connected.isEmpty {
                    SecondaryButton(label: "Add account", icon: "plus", action: setup)
                } else {
                    SectionLabel(text: "New chats")
                    SettingsCard {
                        Toggle("Start with the last model used", isOn: $followLast).padding(14)
                        if !followLast {
                            Divider()
                            Picker("Start with", selection: $fixed) {
                                let items = accounts.connected.flatMap { ModelPreferences.options($0) }
                                if !items.contains(where: { $0.id == fixed }) {
                                    Text("Unavailable · Choose a model").tag(fixed)
                                }
                                ForEach(items) { choice in Text(choice.name).tag(choice.id) }
                            }.padding(14)
                        }
                    }
                    SectionLabel(text: "When inviting a model")
                    ForEach(accounts.connected, id: \.self) { p in
                        ModelDefaultsRow(provider: p).id(p == .openai ? gpt : p == .grok ? grok : Data())
                    }
                }
            }
            .font(Fonts.panel).toggleStyle(.switch).padding(24)
        }
    }
}

private struct ModelDefaultsRow: View {
    let provider: Provider
    @StateObject private var pin: Box<String?>
    @StateObject private var level: Box<String>

    init(provider: Provider) {
        self.provider = provider
        _pin = StateObject(wrappedValue: Box(ModelPreferences.preferred(provider)))
        _level = StateObject(wrappedValue: Box(ModelPreferences.effort(provider)))
    }

    var body: some View {
        let options = ModelPreferences.options(provider)
        let latest = ModelPreferences.latest(in: options, provider: provider)
        let model = pin.value ?? latest?.id ?? ""
        let levels = ModelChoice.efforts(for: model)
        let available = options.contains { $0.id == model }
        SettingsCard {
            HStack(spacing: 10) {
                Avatar(provider: provider, size: 28)
                Text(provider.agent).font(Fonts.bodyStrong)
                Spacer()
                Picker("Model", selection: $pin.value) {
                    Text("Latest available" + (latest.map { " · " + $0.name } ?? "")).tag(nil as String?)
                    if let id = pin.value, !available {
                        Text(ModelChoice.displayName(nil, fallback: id) + " · Unavailable").tag(Optional(id))
                    }
                    ForEach(options) { choice in Text(choice.name).tag(Optional(choice.id)) }
                }
                .labelsHidden().accessibilityLabel("\(provider.agent) model").fixedSize()
                .onChange(of: pin.value) { _, id in
                    ModelPreferences.setPreferred(id, for: provider)
                    if let active = ModelPreferences.resolved(provider) {
                        level.value = ModelPreferences.supportedEffort(active)
                    }
                }
                if available {
                    let chosen = levels.first { $0.0 == level.value }?.0 ?? ModelPreferences.supportedEffort(model)
                    Picker("Thinking", selection: Binding(get: { chosen }, set: {
                        level.value = $0
                        ModelPreferences.setEffort($0, for: provider)
                    })) {
                        ForEach(levels, id: \.0) { id, name in Text(name).tag(id) }
                    }
                    .labelsHidden().fixedSize().accessibilityLabel("\(provider.agent) thinking")
                }
            }.padding(14)
        }
    }
}

struct AccessibilityTab: View {
    @AppStorage("chatTextScale") private var scale = 1.0
    @AppStorage("reduceMotion") private var motion = false
    @AppStorage("highContrast") private var contrast = false
    @AppStorage("announceReplies") private var announce = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionLabel(text: "Chat text")
                SettingsCard {
                    HStack {
                        Slider(value: $scale, in: 0.8...1.6, step: 0.1) { Text("Size") }
                        Text(scale.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit().frame(width: 48)
                        GhostButton(label: "Reset") { scale = 1.0 }
                    }.padding(14)
                    Divider()
                    Text("Here’s what a reply looks like.").font(Fonts.reading).foregroundStyle(Palette.reading).padding(14)
                }
                SectionLabel(text: "Reading")
                SettingsCard {
                    Toggle("Increase contrast", isOn: $contrast).padding(14)
                        .onChange(of: contrast) { _, value in ReadingPreferences.shared.highContrast = value }
                    Divider()
                    Toggle("Reduce motion", isOn: $motion).padding(14)
                    Divider()
                    Toggle("Announce replies with VoiceOver", isOn: $announce).padding(14)
                }
            }
            .font(Fonts.panel).toggleStyle(.switch).padding(24)
        }
    }
}

struct NotificationPreferencesTab: View {
    @AppStorage("notifyRequests") private var requests = true
    @AppStorage("notifyCompletions") private var completions = false
    @AppStorage("notifyFailures") private var failures = true
    @AppStorage("notifySchedules") private var schedules = true
    @AppStorage("confirmStop") private var confirmStop = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionLabel(text: "Notify me about")
                SettingsCard {
                    Toggle("Questions & approvals", isOn: $requests).padding(14)
                    Divider()
                    Toggle("Finished replies", isOn: $completions).padding(14)
                    Divider()
                    Toggle("Failed replies", isOn: $failures).padding(14)
                    Divider()
                    Toggle("Scheduled tasks & reminders", isOn: $schedules).padding(14)
                }
                SectionLabel(text: "Confirmations")
                SettingsCard { Toggle("Ask before stopping a reply", isOn: $confirmStop).padding(14) }
                SecondaryButton(label: "macOS Notifications", icon: "arrow.up.right") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            .font(Fonts.panel).toggleStyle(.switch).padding(24)
        }
    }
}

enum SettingsExport {
    static func transcript(_ messages: [ChatMessage]) -> String {
        messages.compactMap { m -> String? in
            guard m.author != .notice, !m.text.isEmpty else { return nil }
            let label = m.author == .you ? "You" : m.modelName ?? "Assistant"
            return "\(label)\n\(m.text)"
        }.joined(separator: "\n\n")
    }
}

struct StorageTab: View {
    let close: () -> Void
    @Environment(AppModel.self) private var model
    @StateObject private var result = Box("")
    @StateObject private var exporting = Box(false)
    private var memory: SharedMemory { SharedMemory.shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionLabel(text: "On this Mac")
                SettingsCard {
                    LabeledContent("Chats", value: "\(model.sessions.filter { !$0.messages.isEmpty }.count)").padding(14)
                    Divider()
                    LabeledContent("Shared memories", value: "\(memory.facts.count)").padding(14)
                    Divider()
                    Button {
                        close()
                        model.showSchedules = false
                        Workspace.shared.page = .trash
                    } label: {
                        HStack {
                            Text("Recently deleted")
                            Spacer()
                            Text("\(model.trashed.count)")
                            Image(systemName: "chevron.right")
                        }.padding(14).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                SectionLabel(text: "Export a copy")
                Text("Includes chat text, archived chats and shared memories. The file may contain private information.")
                    .font(Fonts.small).foregroundStyle(Palette.text2)
                SecondaryButton(label: "Export text…", icon: "square.and.arrow.up", action: export)
                    .disabled(exporting.value)
                if !result.value.isEmpty { Text(result.value).font(Fonts.small).foregroundStyle(Palette.text2) }
            }.font(Fonts.panel).padding(24)
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "Meldryn.txt"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        exporting.value = true
        result.value = "Exporting…"
        let chats = model.sessions.filter { !$0.inTrash && !$0.messages.isEmpty }.map { ($0.title, $0.messages) }
        let memories = memory.facts.map(\.text)
        DispatchQueue.global(qos: .utility).async {
            var contents = "Shared memories\n\n" + memories.joined(separator: "\n\n")
            for (title, messages) in chats {
                contents += "\n\n---\n\n\(title)\n\n" + SettingsExport.transcript(messages)
            }
            let finished = (try? contents.write(to: destination, atomically: true, encoding: .utf8)) != nil
            DispatchQueue.main.async {
                result.value = finished ? "Exported to \(destination.lastPathComponent)" : "Couldn’t save. Choose another location."
                exporting.value = false
            }
        }
    }
}
