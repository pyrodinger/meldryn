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
        let _ = (gpt, grok)
        let providers = accounts.connected
        let items = providers.flatMap { ModelPreferences.options($0) }
        let starts: [(String, String?)] = [("Last model used", nil)] + items.map { ($0.name, Optional($0.id)) }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if providers.isEmpty {
                    SecondaryButton(label: "Add account", icon: "plus", action: setup)
                } else {
                    SettingsCard {
                        PreferenceRow(title: "Start new chats with") {
                            ChoiceButton(label: "Start new chats with", options: starts, selected: followLast ? nil : fixed,
                                         fallback: "Unavailable · Choose a model", menuWidth: 250, quiet: true) { id in
                                if let id { fixed = id }
                                followLast = id == nil
                            }
                        }.frame(height: 58)
                    }
                    SectionLabel(text: "When inviting a model").padding(.top, 4)
                    SettingsCard {
                        VStack(spacing: 0) {
                            ForEach(providers, id: \.self) { p in
                                ModelDefaultsRow(provider: p)
                                if p != providers.last { Rectangle().fill(Palette.border).frame(height: 1) }
                            }
                        }.padding(5)
                    }
                    Text("Choose a specific model to keep using it for new invites.")
                        .font(Fonts.small).foregroundStyle(Palette.text2)
                }
            }.padding(.horizontal, 26).padding(.vertical, 18)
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

    private func shortName(_ choice: ModelChoice) -> String {
        if provider == .openai && choice.name.hasPrefix("GPT ") { return String(choice.name.dropFirst(4)) }
        return choice.name
    }

    var body: some View {
        let models = ModelPreferences.options(provider)
        let latest = ModelPreferences.latest(in: models, provider: provider)
        let active = models.first { $0.id == (pin.value ?? latest?.id) }
        let options: [(String, String?)] = [("Latest available", nil)] + models.map { (shortName($0), Optional($0.id)) }
        HStack(spacing: 12) {
            Avatar(provider: provider, size: 24)
            Text(provider.agent).font(Fonts.panel)
            Spacer(minLength: 0)
            if let active {
                let levels = ModelChoice.efforts(for: active.id)
                let chosen = ModelPreferences.supportedEffort(level.value, levels: levels.map(\.0))
                ChoiceButton(label: "\(provider.agent) thinking", options: levels.map { ($0.1, $0.0) }, selected: chosen,
                             menuWidth: 174, quiet: true) { effort in
                    level.value = effort
                    ModelPreferences.setEffort(effort, for: provider)
                }
                if pin.value == nil {
                    Text(shortName(active)).font(Fonts.panel).foregroundStyle(Palette.text2).lineLimit(1)
                }
            } else {
                Text(pin.value.map { ModelChoice.short($0) + " · Unavailable" } ?? (models.isEmpty ? "Unavailable" : "Choose a model"))
                    .font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
            }
            ChoiceButton(label: "\(provider.agent) model", options: options, selected: pin.value,
                         width: 152, menuWidth: 246) { id in
                pin.value = id
                ModelPreferences.setPreferred(id, for: provider)
                if let active = ModelPreferences.resolved(provider) {
                    level.value = ModelPreferences.supportedEffort(active)
                }
            }
        }.padding(.horizontal, 12).frame(height: 56)
    }
}

struct PreferenceRow<Trailing: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Fonts.panel).foregroundStyle(Palette.text)
                if let detail {
                    Text(detail).font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            trailing()
        }
        .padding(.horizontal, 16).padding(.vertical, 7).frame(minHeight: detail == nil ? 46 : 60)
    }
}

struct PreferenceSwitch: View {
    let title: String
    var detail: String? = nil
    @Binding var on: Bool

    var body: some View {
        PreferenceRow(title: title, detail: detail) {
            Switch(on: $on).accessibilityLabel(title)
        }
    }
}

struct TextSizeRow: View {
    @AppStorage("chatTextScale") private var scale = 1.0

    var body: some View {
        let options = (8...16).map { ("\($0 * 10)%", $0) }
        let size = Int((ReadingPreferences.clamped(scale) * 10).rounded())
        PreferenceRow(title: "Conversation text size", detail: "Use ⌘+ or ⌘− to resize. ⌘0 resets.") {
            ChoiceButton(label: "Conversation text size", options: options, selected: size, menuWidth: 176) {
                scale = Double($0) / 10
            }
        }
    }
}

struct AccessibilityTab: View {
    @AppStorage("reduceMotion") private var motion = false
    @AppStorage("highContrast") private var contrast = false
    @AppStorage("announceReplies") private var announce = true
    @AppStorage("confirmStop") private var confirmStop = true
    @AppStorage("showKeyboardFocus") private var showKeyboardFocus = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsCard {
                    TextSizeRow()
                    Rectangle().fill(Palette.border).frame(height: 1)
                    PreferenceSwitch(title: "Reduce motion", detail: "Jump directly to messages without animated scrolling.", on: $motion)
                    Rectangle().fill(Palette.border).frame(height: 1)
                    PreferenceSwitch(title: "Increase contrast", detail: "Strengthen text, borders and selected states.", on: $contrast)
                        .onChange(of: contrast) { _, value in ReadingPreferences.shared.highContrast = value }
                }
                SectionLabel(text: "Keyboard and VoiceOver")
                SettingsCard {
                    PreferenceSwitch(title: "Show keyboard focus around chat", on: $showKeyboardFocus)
                    Rectangle().fill(Palette.border).frame(height: 1)
                    PreferenceSwitch(title: "Announce completed replies", detail: "Read the model name and status once a reply finishes.", on: $announce)
                    Rectangle().fill(Palette.border).frame(height: 1)
                    PreferenceSwitch(title: "Confirm before stopping with Escape", on: $confirmStop)
                }
                Text("Escape closes an open menu or search first.").font(Fonts.small).foregroundStyle(Palette.text2)
            }.padding(.horizontal, 26).padding(.vertical, 18)
        }
    }
}

struct NotificationChoices: View {
    @AppStorage("notifyRequests") private var requests = true
    @AppStorage("notifyCompletions") private var completions = false
    @AppStorage("notifyFailures") private var failures = true
    @AppStorage("notifySchedules") private var schedules = true

    var body: some View {
        SettingsCard {
            PreferenceSwitch(title: "Approvals and questions", on: $requests)
            Rectangle().fill(Palette.border).frame(height: 1)
            PreferenceSwitch(title: "Completed work", on: $completions)
            Rectangle().fill(Palette.border).frame(height: 1)
            PreferenceSwitch(title: "Failures and limits", on: $failures)
            Rectangle().fill(Palette.border).frame(height: 1)
            PreferenceSwitch(title: "Scheduled checks", on: $schedules)
        }
    }
}

struct NotificationPreferencesTab: View {
    @AppStorage("confirmStop") private var confirmStop = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionLabel(text: "Notify me about")
                NotificationChoices()
                SectionLabel(text: "Confirmations")
                SettingsCard { PreferenceSwitch(title: "Ask before stopping a reply", on: $confirmStop) }
                Button("macOS Notifications ↗") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }.buttonStyle(QuietActionStyle())
            }
            .padding(.horizontal, 26).padding(.vertical, 18)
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

private struct StorageTotals: Sendable {
    var attachments: Int64 = 0
    var chats: Int64 = 0
    var other: Int64 = 0
    var total: Int64 { attachments + chats + other }

    static func measure(_ root: URL) -> Self? {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys)) else { return nil }
        var totals = Self()
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                  values.isSymbolicLink != true, let count = values.fileSize else { continue }
            switch file.pathComponents.dropFirst(root.pathComponents.count).first {
            case "Pasted", "Shots": totals.attachments += Int64(count)
            case "Sessions": totals.chats += Int64(count)
            default: totals.other += Int64(count)
            }
        }
        return totals
    }
}

struct StorageTab: View {
    @Environment(AppModel.self) private var model
    @StateObject private var result = Box("")
    @StateObject private var exporting = Box(false)
    private var memory: SharedMemory { SharedMemory.shared }

    @StateObject private var sizes = Box<StorageTotals?>(nil)
    @StateObject private var measuring = Box(true)

    private func bytes(_ count: Int64) -> String {
        count == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    var body: some View {
        let root = model.dir.deletingLastPathComponent()
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            SectionLabel(text: "Meldryn on this Mac")
                            Spacer()
                            Button("Show in Finder") { NSWorkspace.shared.open(root) }.buttonStyle(QuietActionStyle())
                        }
                        if let totals = sizes.value {
                            Text(bytes(totals.total)).font(.custom("Geist", size: 22).weight(.medium))
                            storageBar(totals)
                        } else {
                            Text(measuring.value ? "Calculating…" : "Size unavailable").font(Fonts.panel).foregroundStyle(Palette.text2)
                        }
                    }.padding(16)
                }
                SettingsCard {
                    PreferenceRow(title: "Export your data",
                                  detail: "Save chat text, archived chats and shared memories. The file may contain private information.") {
                        Button("Export…", action: export).buttonStyle(QuietActionStyle()).disabled(exporting.value)
                    }
                }
                Text("\(model.sessions.filter { !$0.messages.isEmpty }.count) chats · \(memory.facts.count) shared memories")
                    .font(Fonts.small).foregroundStyle(Palette.text2)
                if !result.value.isEmpty { Text(result.value).font(Fonts.small).foregroundStyle(Palette.text2) }
            }.padding(.horizontal, 26).padding(.vertical, 18)
        }.task {
            let usage = await Task.detached(priority: .utility) { StorageTotals.measure(root) }.value
            sizes.value = usage
            measuring.value = false
        }
    }

    private func storageBar(_ sizes: StorageTotals) -> some View {
        let groups = [("Attachments", sizes.attachments, Palette.accentFill),
                      ("Chats", sizes.chats, Palette.green), ("Other", sizes.other, Palette.text3)]
        return VStack(alignment: .leading, spacing: 12) {
            GeometryReader { g in
                HStack(spacing: 0) {
                    ForEach(groups, id: \.0) { _, value, color in
                        if value > 0 {
                            Capsule().fill(color)
                                .frame(width: g.size.width * CGFloat(value) / CGFloat(max(1, sizes.total)))
                        }
                    }
                }
            }.frame(height: 8).background(Palette.surface2, in: Capsule()).accessibilityHidden(true)
            HStack(spacing: 16) {
                ForEach(groups, id: \.0) { title, value, color in
                    HStack(spacing: 6) {
                        Circle().fill(color).frame(width: 6, height: 6)
                        Text(title)
                        Text(bytes(value))
                    }
                    .font(Fonts.small).foregroundStyle(Palette.text2)
                }
            }
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "Meldryn.txt"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        exporting.value = true
        result.value = "Exporting…"
        let chats = model.sessions.filter { !$0.messages.isEmpty }.map { ($0.title, $0.messages) }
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
