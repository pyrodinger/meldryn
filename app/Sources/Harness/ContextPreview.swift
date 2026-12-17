import SwiftUI

struct ContextPreview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: Session

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Context preview").font(Fonts.bodyStrong)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 28, height: 28) }
                    .buttonStyle(.plain).accessibilityLabel("Close").keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 22).padding(.vertical, 14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    group("In this chat") {
                        if session.members.isEmpty {
                            participant(session.model, role: nil, access: session.turnAccess)
                        } else {
                            ForEach(session.synced) { member in
                                participant(member.model, role: member.once ? "Asked once" : member.role.name,
                                            access: member.id == session.speaker ? session.turnAccess : member.access)
                            }
                        }
                        item("folder", "Working folder", session.folder == model.scratch ? "No project folder" : session.folder.path)
                        if !session.attachments.isEmpty {
                            DisclosureGroup {
                                ForEach(Array(session.attachments.enumerated()), id: \.offset) { _, url in
                                    detail(url.path)
                                }
                            } label: {
                                item("paperclip", "Attached to draft", "\(session.attachments.count)")
                            }
                        }
                    }
                    group("Shared with models") {
                        let own = UserProfile.instructions()
                        let facts = SharedMemory.shared.facts
                        if own.isEmpty {
                            item("text.quote", "Your instructions", "None")
                        } else {
                            DisclosureGroup { detail(own) } label: { item("text.quote", "Your instructions", "Included") }
                        }
                        if facts.isEmpty {
                            item("brain", "Shared memory", "Empty")
                        } else {
                            DisclosureGroup {
                                ForEach(facts) { fact in detail(fact.text) }
                            } label: { item("brain", "Shared memory", "\(facts.count) saved") }
                        }
                        if session.isCollab || session.carryOver || session.chatState.continuedFrom != nil {
                            detail("A model joining this chat can receive earlier messages and tool summaries. Older messages may be shortened.")
                        } else if !session.messages.isEmpty {
                            detail("Replies use this chat’s history. An invited model can see earlier messages.")
                        }
                        if let reply = session.messages.last(where: { $0.handoff != nil }), let handoff = reply.handoff {
                            DisclosureGroup { detail(handoff.sent) } label: {
                                item("arrow.left.arrow.right", "Last handover", reply.agent)
                            }
                        }
                    }
                    group("Available tools") {
                        item("globe", "Browser", tools(for: "harness-browser", requiresWrite: true))
                        item("terminal", "Terminal", tools(for: "harness-terminal", requiresWrite: true))
                        item("link", "Sessions link", tools(for: "harness-sessions", requiresWrite: false))
                        if let connections = session.setup?.connections {
                            let active = connections.filter { $0.status == "connected" && !session.tools.offConnections.contains($0.id) }
                            if !active.isEmpty {
                                DisclosureGroup { detail(active.map(\.name).joined(separator: " · ")) } label: {
                                    item("puzzlepiece.extension", "Connections", "\(active.count) connected")
                                }
                            }
                        }
                        detail("With the sessions link, models can look up other chats and ask for details. Providers may also use their own tools and project instructions.")
                    }
                }.padding(22)
            }
        }
        .foregroundStyle(Palette.text).font(Fonts.panel)
        .frame(width: 510, height: 510)
        .background(Palette.bg)
    }

    private func tools(for server: String, requiresWrite: Bool) -> String {
        guard ToolServer.available else { return "Unavailable" }
        func allows(_ p: Provider, _ access: Access, restricted: Bool) -> Bool {
            !restricted && (!requiresWrite || access != .plan) &&
                (p != .claude || !session.tools.offConnections.contains(server))
        }
        if session.members.isEmpty {
            return allows(session.provider, session.turnAccess, restricted: session.restricted) ? "Available" : "Off"
        }
        let names = session.synced.compactMap { m -> String? in
            let current = m.id == session.speaker
            guard allows(m.provider, current ? session.turnAccess : m.access,
                         restricted: m.role == .reviewer || (current && session.restricted)) else { return nil }
            return m.name
        }
        return names.isEmpty ? "Off" : names.joined(separator: " · ")
    }

    private func participant(_ id: String, role: String?, access: Access) -> some View {
        HStack(spacing: 8) {
            Avatar(provider: Provider.of(id), size: 16)
            Text(ModelChoice.displayName(nil, fallback: id))
            if let role { Text(role).font(Fonts.small).foregroundStyle(Palette.text2) }
            Spacer(minLength: 4)
            Text(access.name).font(Fonts.smallStrong).foregroundStyle(Palette.text2)
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Fonts.smallStrong).foregroundStyle(Palette.text2)
            VStack(alignment: .leading, spacing: 12) { content() }
                .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border))
        }
    }

    private func item(_ icon: String, _ title: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).frame(width: 16).foregroundStyle(Palette.text2)
            Text(title).fixedSize()
            Spacer(minLength: 4)
            Text(value).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(2)
                .truncationMode(.middle).multilineTextAlignment(.trailing).help(value)
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(Fonts.small).foregroundStyle(Palette.text2).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
}
