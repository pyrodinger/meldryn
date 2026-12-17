import SwiftUI

/// "Where we are", at the top of the side panel: a short summary, who's working now and who's next,
/// what's waiting on you, what's done and the files changed. Live; nothing to refresh.
struct WhereBlock: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @StateObject private var showDone = Box(false)
    @StateObject private var more = Box(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            summary
            let waits = waiting
            if !waits.isEmpty {
                section("Waiting on you", count: waits.count) {
                    ForEach(waits) { w in
                        Row(icon: "exclamationmark.circle", tint: Palette.amber, text: w.text) {
                            if let label = w.button {
                                Button(action: w.action) {
                                    Text(label).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                                        .padding(.horizontal, 12).frame(height: 28)
                                        .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            if let done = session.summary?.done, !done.isEmpty {
                // Folded by default: a line you open when you want the list.
                VStack(alignment: .leading, spacing: 4) {
                    Button { showDone.value.toggle() } label: {
                        HStack(spacing: 6) {
                            Text("Done").font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                            CountBadge(count: done.count)
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.text3)
                                .rotationEffect(.degrees(showDone.value ? 90 : 0))
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if showDone.value {
                        ForEach(done, id: \.self) { d in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.green).frame(width: 16)
                                Text(d).font(Fonts.panel).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Summary

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Where we are").font(Fonts.smallStrong).foregroundStyle(Palette.text3)
            if let s = session.summary {
                Text(s.text).font(Fonts.panel).foregroundStyle(Palette.reading).lineHeight(13, 20)
                    .lineLimit(more.value ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .onTapGesture { more.value.toggle() }
                    .help("Updated " + Self.ago(s.at))
            } else {
                Text(session.messages.contains { $0.author == .claude } ? "Writing a summary…" : "A summary shows after the first reply.")
                    .font(Fonts.small).foregroundStyle(Palette.text3)
            }
        }
    }

    static func ago(_ d: Date) -> String {
        Date().timeIntervalSince(d) < 60 ? "just now" : RelativeDateTimeFormatter().localizedString(for: d, relativeTo: Date())
    }

    // MARK: Waiting on you

    private struct Wait: Identifiable { let id: String; let text: String; let button: String?; let action: () -> Void }

    private var waiting: [Wait] {
        let who = session.who
        var out: [Wait] = []
        func show(_ id: String) -> () -> Void { { NotificationCenter.default.post(name: .jumpToRequest, object: id) } }
        for a in session.approvals {
            out.append(Wait(id: "a" + a.id, text: "\(who) needs your OK to \(a.plain)", button: "Show", action: show(a.id)))
        }
        for q in session.questions { out.append(Wait(id: "q" + q.id, text: "\(who) has a question", button: "Answer", action: show(q.id))) }
        for p in session.plans { out.append(Wait(id: "p" + p.id, text: "A plan is ready for you", button: "Review", action: show(p.id))) }
        for c in session.setup?.connections ?? [] where c.status == "needs-auth" && !c.id.isEmpty {
            let busy = model.signingIn.contains(c.id)
            out.append(Wait(id: "c" + c.id, text: busy ? "\(c.name): finish in your browser" : "\(c.name) needs sign-in",
                            button: busy ? nil : "Connect", action: { [model, session] in model.signIn(c.id, in: session) }))
        }
        if !session.queued.isEmpty {
            out.append(Wait(id: "queued", text: session.queued.count == 1 ? "1 message waiting to send" : "\(session.queued.count) messages waiting to send", button: nil, action: {}))
        }
        return out
    }

    // MARK: Parts

    private func section<C: View>(_ title: String, count: Int?, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title).font(Fonts.smallStrong).foregroundStyle(Palette.text3)
                if let count { CountBadge(count: count) }
            }
            VStack(alignment: .leading, spacing: 0) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private struct Row<Trailing: View>: View {
        let icon: String
        let tint: Color
        let text: String
        @ViewBuilder let trailing: () -> Trailing

        var body: some View {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint).frame(width: 16)
                Text(text).font(Fonts.small).foregroundStyle(Palette.text).lineLimit(2)
                Spacer(minLength: 8)
                trailing()
            }
            .frame(minHeight: 32)
        }
    }
}

extension Notification.Name {
    static let scrollChatToEnd = Notification.Name("scrollChatToEnd")
}
