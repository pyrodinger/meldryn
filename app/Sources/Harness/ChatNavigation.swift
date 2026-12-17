import SwiftUI

struct LinkedChats: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let close: () -> Void

    var body: some View {
        let state = session.chatState
        let original = model.sessions.first { $0.id == (state.continuedFrom ?? state.editedFrom) }
        let next = model.sessions.filter { $0.chatState.continuedFrom == session.id || $0.chatState.editedFrom == session.id }
        if original != nil || !next.isEmpty {
            MenuDivider()
            if let original {
                MenuItem(icon: "arrow.uturn.backward", title: state.editedFrom == nil ? "Previous chat" : "Original version") {
                    close()
                    original.jumpTarget = state.originalMessage
                    model.select(original)
                }.help(original.title)
            }
            if let fresh = next.first, next.count == 1 {
                MenuItem(icon: "arrow.forward", title: fresh.chatState.editedFrom == nil ? "Continued chat" : "Edited version") {
                    close()
                    model.select(fresh)
                }.help(fresh.title)
            } else if !next.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(next) { chat in
                            MenuItem(icon: "arrow.forward", title: chat.title, subtitle: chat.updated.formatted(date: .abbreviated, time: .shortened)) {
                                close()
                                model.select(chat)
                            }.lineLimit(1)
                        }
                    }
                }.frame(height: min(CGFloat(next.count) * 50, 150))
            }
        }
    }
}

struct EditChatPrompt: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: Session
    let message: ChatMessage
    @StateObject private var text = Box("")

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit in a new chat").font(Fonts.title)
            Text("The original chat and its later replies stay here. Review the draft before sending.")
                .font(Fonts.body).foregroundStyle(Palette.text2)
            TextEditor(text: $text.value).font(Fonts.body).scrollContentBackground(.hidden)
                .padding(10).background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Spacer()
                GhostButton(label: "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                PrimaryButton(label: "Open draft") {
                    guard let r = LongChat.edited(session, before: message.id, text: text.value) else { return }
                    dismiss()
                    model.openDerivedChat(r, from: session)
                }
                .disabled(text.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !LongChat.betweenTasks(session))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 500, height: 360).foregroundStyle(Palette.text).background(Palette.bg)
        .onAppear { text.value = message.text }
    }
}

struct ChatIndex: View {
    let session: Session
    let jump: (UUID) -> Void
    @StateObject private var tab = Box(0)
    @StateObject private var filter = Box("")

    private var rows: [ChatMessage] {
        session.messages.filter { m in
            let include = tab.value == 0 ? session.bookmarks.contains(m.id) :
                tab.value == 1 ? m.author == .you : m.report != nil
            return include && (filter.value.isEmpty || m.text.localizedCaseInsensitiveContains(filter.value))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Bookmarks").font(Fonts.bodyStrong)
                Spacer()
                Button { session.showBookmarks = false } label: {
                    Image(systemName: "xmark").font(Fonts.smallStrong).foregroundStyle(Palette.text2).frame(width: 24, height: 24)
                }.buttonStyle(.plain).accessibilityLabel("Close bookmarks").keyboardShortcut(.cancelAction)
            }
            Text(session.title).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
            HStack {
                let reports = session.messages.contains(where: { $0.report != nil })
                ChoiceTabs(options: [("Saved", 0), ("Prompts", 1)] + (reports ? [("Reports", 2)] : []),
                           selected: tab.value) { tab.value = $0 }
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.text2)
                TextField("Filter", text: $filter.value).textFieldStyle(.plain).font(Fonts.panel)
            }.padding(.horizontal, 12).frame(height: 34)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border))
            let items = rows
            if items.isEmpty {
                Text(tab.value == 0 && session.bookmarks.isEmpty ? "Right-click a message to bookmark it." : "No matches")
                    .font(Fonts.body).foregroundStyle(Palette.text2).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(items) { m in
                            Button { jump(m.id) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(m.author == .you ? "You" : m.agent)
                                        .font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                                    Text(m.text.isEmpty ? (m.report == nil ? "Attachment" : "Team report") : m.text)
                                        .lineLimit(3).font(Fonts.panel)
                                    HStack {
                                        Text(m.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(Palette.text2)
                                        Spacer()
                                        Text("Jump").foregroundStyle(Palette.accent)
                                    }.font(Fonts.small).padding(.top, 4)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10).background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(16).frame(maxHeight: .infinity, alignment: .topLeading).foregroundStyle(Palette.text).background(Palette.bg)
    }
}

struct PromptRail: View {
    let prompts: [ChatMessage]
    let current: UUID?
    let jump: (UUID) -> Void
    let start: () -> Void
    @StateObject private var hovered = Box<UUID?>(nil)

    private func sampled(_ height: CGFloat) -> [ChatMessage] {
        let n = min(max(2, Int(height / 14)), prompts.count)
        guard n > 1 else { return prompts }
        return (0..<n).map { prompts[$0 * (prompts.count - 1) / (n - 1)] }
    }

    var body: some View {
        GeometryReader { g in
            let items = sampled(max(0, g.size.height - 64))
            VStack(spacing: 0) {
                Button(action: start) {
                    Image(systemName: "arrow.up.to.line").font(.system(size: 11, weight: .medium)).frame(width: 24, height: 28)
                }
                .accessibilityLabel("First message").help("First message")
                ForEach(items) { prompt in
                    let hot = hovered.value == prompt.id
                    let label = prompt.text.isEmpty ? "Attached files" : String(prompt.text.prefix(140))
                    Button { jump(prompt.id) } label: {
                        Capsule().fill(hot || current == prompt.id ? Palette.accent : Palette.text3.opacity(0.55))
                            .frame(width: hot || current == prompt.id ? 15 : 8, height: 2)
                            .frame(width: 24, height: 14).contentShape(Rectangle())
                    }
                    .onHover { over in hovered.value = over ? prompt.id : nil }
                    .accessibilityLabel("Go to prompt, " + label)
                    .overlay(alignment: .trailing) {
                        if hot {
                            Text(label).font(Fonts.small).foregroundStyle(Palette.text).lineLimit(2)
                                .frame(width: 218, alignment: .leading).padding(10)
                                .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
                                .shadow(color: .black.opacity(0.16), radius: 8, y: 2)
                                .offset(x: -28).allowsHitTesting(false)
                        }
                    }.zIndex(hot ? 1 : 0)
                }
            }
            .buttonStyle(.plain).foregroundStyle(Palette.text2)
            .frame(maxHeight: .infinity, alignment: .center)
        }.frame(width: 24)
    }
}

struct MessageFrames: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct ReadingControls: View {
    let count: Int
    let resume: (() -> Void)?
    let firstUnread: (() -> Void)?
    let end: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if let resume {
                Button(action: resume) { Label("Back to reading", systemImage: "arrow.uturn.backward") }
            }
            if let firstUnread, count > 0 {
                Button("\(count) new", action: firstUnread).foregroundStyle(Palette.accent)
            }
            Button(action: end) {
                Image(systemName: "arrow.down").font(.system(size: 13, weight: .medium)).frame(width: 22, height: 28)
            }.accessibilityLabel("Latest message").help("Latest message")
        }
        .font(Fonts.smallStrong).buttonStyle(.plain).foregroundStyle(Palette.text)
        .padding(.horizontal, 8).frame(height: 34).background(Palette.surface2, in: Capsule())
        .overlay(Capsule().strokeBorder(Palette.borderStrong)).shadow(color: .black.opacity(0.14), radius: 7, y: 2)
        .padding(.bottom, 8)
    }
}
