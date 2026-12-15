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
            if session.isWorking { now }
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
            let files = changed
            if !files.isEmpty {
                section("Files changed", count: files.count) {
                    ForEach(files, id: \.path) { f in
                        Button { model.changesFile = f.path; model.panelTab = .changes } label: {
                            Row(icon: "doc", tint: Palette.text2, text: f.name) {
                                if f.added > 0 { Text("+\(f.added)").font(Fonts.smallStrong).foregroundStyle(Palette.green).monospacedDigit() }
                                if f.removed > 0 { Text("−\(f.removed)").font(Fonts.smallStrong).foregroundStyle(Palette.red).monospacedDigit() }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help("See every change to \(f.name)")
                    }
                }
            }
        }
    }

    // MARK: Summary

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Where we are").font(Fonts.smallStrong).foregroundStyle(Palette.text2)
            if let s = session.summary {
                Text(s.text).font(Fonts.panel).foregroundStyle(Palette.text).lineHeight(13, 18)
                    .lineLimit(more.value ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .onTapGesture { more.value.toggle() }
                    .help(more.value ? "" : "Click for all of it")
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text("Updated " + Self.ago(s.at)).font(Fonts.small).foregroundStyle(Palette.text3)
                }
            } else {
                Text(session.messages.contains { $0.author == .claude } ? "Writing a summary…" : "A summary shows after the first reply.")
                    .font(Fonts.small).foregroundStyle(Palette.text3)
            }
        }
    }

    static func ago(_ d: Date) -> String {
        Date().timeIntervalSince(d) < 60 ? "just now" : RelativeDateTimeFormatter().localizedString(for: d, relativeTo: Date())
    }

    // MARK: Now

    private var now: some View {
        section("Now", count: nil) {
            if case let .working(since, activity) = session.state {
                let who = session.current
                HStack(spacing: 8) {
                    Avatar(provider: session.provider, size: 20)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(who.map { "\(MemberChips.label($0, in: session)) · \($0.role.name)" } ?? session.provider.agent)
                            .font(Fonts.smallStrong).foregroundStyle(Palette.text)
                        HStack(spacing: 4) {
                            Text(activity).lineLimit(1)
                            Text("·")
                            Text(since, style: .timer).monospacedDigit()
                        }
                        .font(Fonts.small).foregroundStyle(Palette.text2)
                    }
                    Spacer(minLength: 0)
                }
                .padding(8)
            }
            ForEach(session.turns.compactMap { id in session.members.first { $0.id == id } }) { m in
                HStack(spacing: 8) {
                    Avatar(provider: m.provider, size: 20)
                    Text("\(MemberChips.label(m, in: session)) · up next").font(Fonts.small).foregroundStyle(Palette.text2)
                    Spacer(minLength: 0)
                }
                .padding(8)
            }
        }
    }

    // MARK: Waiting on you

    private struct Wait: Identifiable { let id: String; let text: String; let button: String?; let action: () -> Void }

    private var waiting: [Wait] {
        let who = session.provider.agent
        var out: [Wait] = []
        let show = { NotificationCenter.default.post(name: .scrollChatToEnd, object: nil) }
        for a in session.approvals {
            let what = a.summary.components(separatedBy: "\n").first.map { $0.count > 40 ? $0.prefix(40) + "…" : Substring($0) } ?? ""
            out.append(Wait(id: "a" + a.id, text: "\(who) \(a.title)" + (what.isEmpty ? "" : ": \(what)"), button: "Show", action: show))
        }
        for q in session.questions { out.append(Wait(id: "q" + q.id, text: "\(who) has a question", button: "Answer", action: show)) }
        for p in session.plans { out.append(Wait(id: "p" + p.id, text: "A plan is ready for you", button: "Review", action: show)) }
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

    // MARK: Files changed

    private struct Changed { let path: String; let name: String; var added: Int; var removed: Int }

    private var changed: [Changed] {
        var order: [String] = [], by: [String: Changed] = [:]
        let steps = session.messages.flatMap { $0.steps ?? [] } + session.liveSteps
        for s in steps where s.kind == .edit && !s.failed {
            guard let path = s.detail, !path.isEmpty else { continue }
            let base = session.folder.path + "/"
            let name = path.hasPrefix(base) ? String(path.dropFirst(base.count)) : (path as NSString).lastPathComponent
            if by[path] == nil { order.append(path); by[path] = Changed(path: path, name: name, added: 0, removed: 0) }
            by[path]!.added += s.added ?? 0
            by[path]!.removed += s.removed ?? 0
        }
        return order.compactMap { by[$0] }
    }

    // MARK: Parts

    private func section<C: View>(_ title: String, count: Int?, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title).font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                if let count { CountBadge(count: count) }
            }
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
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
            .padding(.leading, 8).padding(.trailing, 4).frame(minHeight: 36)
        }
    }
}

extension Notification.Name {
    static let scrollChatToEnd = Notification.Name("scrollChatToEnd")
}
