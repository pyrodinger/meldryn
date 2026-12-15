import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    /// What happens to a waiting message next.
    static func queuedLabel(_ i: Int, _ q: QueuedMessage, in s: Session) -> String {
        if i > 0 { return "Sends after the one above" }
        return q.held == true ? "Not sent · Meldryn closed first" : "Sends when \(s.provider.agent) finishes"
    }

    @Environment(AppModel.self) private var model
    let session: Session

    var body: some View {
        VStack(spacing: 0) {
            Header(session: session)
            if session.messages.isEmpty && !session.isWorking {
                EmptyChat(provider: session.provider).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Conversation(session: session)
            }
            ToolHintSlot(session: session)
            Composer(session: session)
        }
        .frame(maxWidth: .infinity)
        // File paths in replies open in your editor, at the line when there is one.
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == PathLink.scheme else { return .systemAction }
            PathLink.open(url, in: session.folder)
            return .handled
        })
    }
}

private struct Header: View {
    @Environment(AppModel.self) private var model
    let session: Session

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text(session.title).font(Fonts.title).foregroundStyle(Palette.text).lineLimit(1)
                Text(folderLabel).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
            }
            .frame(minWidth: 240, alignment: .leading)   // the title keeps room; member chips shrink to logos first
            Spacer(minLength: 16)
            MemberChips(session: session).layoutPriority(1)
            Button { model.showDetails.toggle() } label: {
                Image(systemName: "sidebar.right").font(.system(size: 14))
                    .foregroundStyle(model.showDetails ? Palette.text : Palette.text2)
                    .frame(width: 32, height: 32)
                    .background(model.showDetails ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(model.showDetails ? "Hide details (⌘I)" : "Show details (⌘I)")
        }
        .padding(.horizontal, 24)
        .frame(height: 64)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.border).frame(height: 1) }
    }

    private var folderLabel: String {
        if session.isCollab {
            let who = "Collaboration · " + session.members.filter { !$0.once }.map { MemberChips.label($0, in: session) }.joined(separator: ", ")
            return session.folder == model.scratch ? who + " · no project folder" : who + " · " + session.folder.path
        }
        return session.folder == model.scratch ? "One-on-one with \(session.provider.agent) · no project folder" : "One-on-one with \(session.provider.agent) · \(session.folder.path)"
    }
}

private struct EmptyChat: View {
    let provider: Provider
    var body: some View {
        VStack(spacing: 12) {
            Avatar(provider: provider)
            Text("New session with \(provider.agent)").font(Fonts.bodyStrong).foregroundStyle(Palette.text)
            Text("Type to start.").font(Fonts.small).foregroundStyle(Palette.text2)
        }
    }
}

private struct Conversation: View {
    @Environment(AppModel.self) private var model
    let session: Session
    /// Follow the reply as it streams, but only while you're at the bottom; scrolling up to read stops the follow.
    @StateObject private var following = Box(true)
    @StateObject private var room = Box<CGFloat>(0)   // how tall the visible part is

    // Find in chat (⌘F), as in Claude and ChatGPT: the matching message is scrolled to and marked.
    @StateObject private var finding = Box(false)
    @StateObject private var query = Box("")
    @StateObject private var pick = Box(0)
    @FocusState private var findFocused: Bool

    private var matches: [UUID] {
        let q = query.value.trimmingCharacters(in: .whitespaces)
        guard finding.value, !q.isEmpty else { return [] }
        return session.messages.filter { $0.author != .notice && $0.text.localizedCaseInsensitiveContains(q) }.map(\.id)
    }

    private func show(_ i: Int, _ proxy: ScrollViewProxy) {
        let m = matches
        guard !m.isEmpty else { return }
        pick.value = (i % m.count + m.count) % m.count
        following.value = false
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(m[pick.value], anchor: .center) }
    }

    private func findBar(_ proxy: ScrollViewProxy) -> some View {
        let m = matches
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Palette.text2)
            TextField("Find in chat", text: $query.value)
                .textFieldStyle(.plain).font(Fonts.body).foregroundStyle(Palette.text)
                .focused($findFocused)
                .onSubmit { show(pick.value + 1, proxy) }
                .onChange(of: query.value) { pick.value = 0; show(0, proxy) }
                .onKeyPress(.escape) { finding.value = false; query.value = ""; return .handled }
            if !query.value.isEmpty {
                Text(m.isEmpty ? "No results" : "\(pick.value + 1) of \(m.count)").font(Fonts.small).foregroundStyle(Palette.text2).monospacedDigit()
            }
            Button { show(pick.value - 1, proxy) } label: { Image(systemName: "chevron.up").font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24) }
                .buttonStyle(.plain).foregroundStyle(Palette.text2).disabled(m.isEmpty).help("Previous (⇧↩)")
                .keyboardShortcut(.return, modifiers: .shift)
            Button { show(pick.value + 1, proxy) } label: { Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24) }
                .buttonStyle(.plain).foregroundStyle(Palette.text2).disabled(m.isEmpty).help("Next (↩)")
            Button { finding.value = false; query.value = "" } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24) }
                .buttonStyle(.plain).foregroundStyle(Palette.text2).help("Close (Esc)")
        }
        .padding(.leading, 12).padding(.trailing, 4).frame(width: 360, height: 40)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.borderStrong))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        .padding(12)
    }

    private func toEnd(_ proxy: ScrollViewProxy) {
        following.value = true
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) }
    }

    var body: some View {
        ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        ForEach(session.messages) { m in
                            teamRow(m, proxy) {
                            MessageRow(message: m, isLast: m.id == session.messages.last?.id && !session.isWorking,
                                       found: finding.value && matches.indices.contains(pick.value) && matches[pick.value] == m.id,
                                       retry: { model.retry(session) },
                                       reply: { session.replying = m.id; NotificationCenter.default.post(name: .focusComposer, object: nil) },
                                       jump: { id in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) } },
                                       edit: model.canEdit(m, in: session) ? {
                                           if let (text, _) = model.edit(m, in: session) {
                                               NotificationCenter.default.post(name: .fillComposer, object: text)
                                           }
                                       } : nil,
                                       branch: model.canBranch(m, in: session) ? { model.branch(m, in: session) } : nil)
                                .equatable()
                            }
                            .id(m.id)
                            .transition(.opacity)
                        }
                        ForEach(session.sideRuns) { r in SideRunCard(session: session, run: r).transition(.opacity) }
                        if session.isWorking { LiveReply(session: session).transition(.opacity) }
                        ForEach(session.approvals) { a in ApprovalCard(session: session, approval: a).transition(.opacity) }
                        ForEach(session.questions) { q in QuestionCard(session: session, question: q).transition(.opacity) }
                        ForEach(session.plans) { p in PlanCard(session: session, plan: p).transition(.opacity) }
                        QueuedList(session: session)
                        // A tall invisible marker over the last 200pt: still on screen while new text arrives,
                        // gone only when you scroll up to read. That decides whether to keep following.
                        Color.clear.frame(height: 200).padding(.top, -200)
                            .onAppear { following.value = true }
                            .onDisappear { following.value = false }
                        Color.clear.frame(height: 1).id("end")
                            .onReceive(NotificationCenter.default.publisher(for: .scrollChatToEnd)) { _ in toEnd(proxy) }
                    }
                    .animation(Motion.settle, value: shape)
                    .frame(maxWidth: 720)
                    .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 40)
                    .frame(maxWidth: .infinity)
                    // A short chat fills the window from the top, so there's nothing to scroll.
                    .frame(minHeight: room.value, alignment: .top)
                }
                .background(GeometryReader { g in Color.clear
                    .onAppear { room.value = g.size.height }
                    .onChange(of: g.size.height) { _, h in room.value = h } })
                .scrollIndicators(.hidden)
                .defaultScrollAnchor(.bottom)
                // The team's plan stays in sight over the chat while it runs.
                .safeAreaInset(edge: .top, spacing: 0) {
                    VStack(spacing: 0) { CheckInBar(session: session); PlanPin(session: session) }.background(Palette.bg)
                        .animation(Motion.settle, value: session.plan?.live)
                }
                // Text fades out above the message bar instead of running into it.
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [Palette.bg.opacity(0), Palette.bg], startPoint: .top, endPoint: .bottom)
                        .frame(height: 32).allowsHitTesting(false)
                }
                .overlay(alignment: .topTrailing) { if finding.value { findBar(proxy) } }
                .background(Button("") { finding.value = true; findFocused = true }.keyboardShortcut("f").opacity(0).allowsHitTesting(false))
            .onChange(of: session.messages.count) { following.value = true; withAnimation(Motion.settle) { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: session.live.count) { follow(proxy) }
            .onChange(of: session.approvals.count) { follow(proxy) }
            .onChange(of: session.questions.count + session.plans.count) { follow(proxy) }
            .onChange(of: session.queued.count) { follow(proxy) }
            .onChange(of: session.liveSteps.count) { follow(proxy) }
        }
    }

    private func follow(_ proxy: ScrollViewProxy) {
        if following.value { withAnimation(Motion.follow) { proxy.scrollTo("end", anchor: .bottom) } }
    }

    /// What's in the chat, not how long it is: streaming words don't count as a change of shape.
    private var shape: [Int] {
        [session.messages.count, session.isWorking ? 1 : 0, session.sideRuns.count, session.approvals.count,
         session.questions.count, session.plans.count, session.plan?.phase == .proposed ? 1 : 0]
    }

    /// Collaboration rows: a step handed on, a finished step folded, the team's report, a proposed plan.
    @ViewBuilder private func teamRow<Row: View>(_ m: ChatMessage, _ proxy: ScrollViewProxy, @ViewBuilder row: @escaping () -> Row) -> some View {
        if m.checkIn != nil, m.author == .you {
            CheckInLabel(message: m)
        } else if let p = m.pass {
            PassLine(message: m, pass: p)
        } else if let r = m.report {
            ReportCard(session: session, message: m, report: r)
        } else if let id = m.step {
            FoldedStep(message: m, step: session.plan?.steps.first { $0.id == id }, full: row)
        } else if m.planned == true, session.plan?.proposedIn == m.id, session.plan?.phase == .proposed {
            VStack(alignment: .leading, spacing: 12) {
                row()
                PlanProposal(session: session)
            }
        } else {
            row()
        }
    }
}

/// One-on-one: no name or logo on replies — you know who you're talking to.
/// The time sits quietly under every message; Copy and Retry show on hover.
struct MessageRow: View, Equatable {
    let message: ChatMessage
    let isLast: Bool
    var found = false                  // the message Find in chat is on
    let retry: () -> Void
    var reply: () -> Void = {}
    var jump: (UUID) -> Void = { _ in }
    var edit: (() -> Void)? = nil      // only when the model can go back to before this message
    var branch: (() -> Void)? = nil
    @StateObject private var hover = Box(false)
    @StateObject private var copied = Box(false)

    static func == (a: MessageRow, b: MessageRow) -> Bool {
        a.message == b.message && a.isLast == b.isLast && a.found == b.found && (a.edit == nil) == (b.edit == nil) && (a.branch == nil) == (b.branch == nil)
    }

    /// "/pstack:bro make it short" → ("pstack:bro", "make it short")
    static func command(_ text: String) -> (String?, String) {
        // Followed by a space or the end, so a path like /Users/me stays text.
        guard let r = text.range(of: #"^/[A-Za-z0-9][A-Za-z0-9:._-]*(?=\s|$)"#, options: .regularExpression) else { return (nil, text) }
        return (String(text[r].dropFirst()), text[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        content
            .padding(8)
            .background(found ? Palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 12))
            .padding(-8)
    }

    @ViewBuilder private var content: some View {
        switch message.author {
        case .notice:
            NoticeLine(message: message)
        case .you:
            VStack(alignment: .trailing, spacing: 8) {
                if let quote = message.quote {
                    Button { if let id = message.replyTo { jump(id) } } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrowshape.turn.up.left").font(.system(size: 10)).foregroundStyle(Palette.text3)
                            Text("\(message.quoteWho.map { $0 == "your own" ? "You" : $0 } ?? "Reply"): \(quote.replacingOccurrences(of: "\n", with: " "))")
                                .font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1).truncationMode(.tail)
                        }
                        .frame(maxWidth: 480, alignment: .trailing)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("Show the message this replies to")
                }
                if let files = message.files, !files.isEmpty { Attached(files: files) }
                if !message.text.isEmpty {
                    HStack {
                        Spacer(minLength: 80)
                        let (command, rest) = Self.command(message.text)
                        VStack(alignment: .leading, spacing: 8) {
                            // A skill or command shows as itself, not as plain text.
                            if let command {
                                HStack(spacing: 8) {
                                    Image(systemName: "sparkles").font(.system(size: 11)).foregroundStyle(Palette.accent)
                                    Text(command).font(Fonts.smallStrong).foregroundStyle(Palette.accent)
                                }
                                .padding(.horizontal, 8).frame(height: 24)
                                .background(Palette.accentSoft, in: RoundedRectangle(cornerRadius: 6))
                            }
                            if !rest.isEmpty {
                                Text(rest).font(Fonts.reading).foregroundStyle(Palette.text).lineHeight(14, 22)
                                    .textSelection(.enabled)
                                    .overlay(alignment: .topLeading) { TagOverlay(text: rest, spacing: 22 - 14 * 1.2, ground: Palette.surface2) }
                            }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                HStack(spacing: 8) {
                    if hover.value {
                        Action(icon: copied.value ? "checkmark" : "doc.on.doc", label: copied.value ? "Copied" : "Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message.text, forType: .string)
                            copied.value = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied.value = false }
                        }
                        if let edit { Action(icon: "pencil", label: "Edit", action: edit) }
                    }
                    time
                }
                .frame(height: 24)
            }
            .contentShape(Rectangle())
            .onHover { hover.value = $0 }
        case .claude:
            VStack(alignment: .leading, spacing: 12) {
                // In a collaboration each reply says who said it.
                if let role = message.role {
                    HStack(spacing: 8) {
                        Avatar(provider: Provider.of(message.speaker ?? ""), size: 20)
                        Text(Provider.of(message.speaker ?? "").agent).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                        Text(role).font(Fonts.small).foregroundStyle(Palette.text2)
                    }
                }
                if let h = message.handoff { HandoffLine(handoff: h, agent: message.agent) }
                let steps = message.steps ?? []
                ReplyBody(text: message.text, steps: steps, thoughtSeconds: message.thoughtSeconds, thinking: message.thinking)
                if let mems = message.memories, !mems.isEmpty { SavedMemoryCard(texts: mems) }
                if steps.contains(where: { $0.kind == .edit }) { EditCards(steps: steps) }
                let pages = steps.filter { $0.kind == .web }.flatMap { $0.urls ?? [] }
                if !pages.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Sources").font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                        Sources(urls: Array(NSOrderedSet(array: pages).array as? [String] ?? pages))
                    }
                }
                if message.stopped {
                    Text("Stopped").font(Fonts.small).foregroundStyle(Palette.text2)
                }
                if let error = message.error {
                    Text(error).font(Fonts.small).foregroundStyle(Palette.text)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.redSoft, in: RoundedRectangle(cornerRadius: 8))
                }
                HStack(spacing: 8) {
                    time
                    if let t = message.tokens { TokenMeta(use: t) }
                    if hover.value || isLast {
                        Action(icon: copied.value ? "checkmark" : "doc.on.doc", label: copied.value ? "Copied" : "Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message.text, forType: .string)
                            copied.value = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied.value = false }
                        }
                        Action(icon: "arrowshape.turn.up.left", label: "Reply", action: reply)
                        if let branch { Action(icon: "arrow.triangle.branch", label: "Branch", action: branch) }
                        if isLast { Action(icon: "arrow.counterclockwise", label: "Retry", action: retry) }
                    }
                }
                .frame(height: 24)
            }
            .contentShape(Rectangle())
            .onHover { hover.value = $0 }
        }
    }

    private var time: some View {
        Text(message.date, format: .dateTime.hour().minute()).font(Fonts.small).foregroundStyle(Palette.text3)
            .help(message.modelName.map { "\($0) · \(message.date.formatted(date: .abbreviated, time: .shortened))" } ?? "")
    }

    private struct Action: View {
        let icon: String
        let label: String
        let action: () -> Void
        @StateObject private var hover = Box(false)
        var body: some View {
            Button(action: action) {
                HStack(spacing: 8) {
                    Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                    Text(label).font(Fonts.small)
                }
                .foregroundStyle(Palette.text2)
                .padding(.horizontal, 8).frame(height: 24)
                .background(hover.value ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hover.value = $0 }
        }
    }
}

/// The reply still coming in, then one quiet line: dots, "8s · 396 tokens · Thinking".
private struct LiveReply: View {
    @Environment(AppModel.self) private var model
    let session: Session

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ReplyBody(text: session.isCollab ? TeamPlan.hide(SharedMemory.hide(session.live), inStep: session.plan?.phase == .running) : SharedMemory.hide(session.live), steps: session.liveSteps,
                      thoughtSeconds: session.thoughtSeconds > 0 ? session.thoughtSeconds : nil,
                      thinking: session.liveThinking.isEmpty ? nil : session.liveThinking, live: true, stop: { model.stop(session) })
            if case let .working(since, activity) = session.state {
                ActivityLine(since: since, tokens: session.liveTokens, activity: activity,
                             who: session.isCollab ? session.current.map { "\($0.name) · \($0.once ? "Asked once" : $0.role.name)" } : nil)
            }
            if session.isCollab { NextUp(session: session) }
        }
    }
}

/// A tool use waiting for you, in the chat. Allow once, allow for the session, or say no —
/// and type what it should do instead.
private struct ApprovalCard: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let approval: Approval
    @StateObject private var instead = Box("")

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Avatar(provider: session.provider, size: 20)
                Text("\(session.provider.agent) \(approval.title)").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                Spacer()
                Text(session.access.name).font(Fonts.small).foregroundStyle(Palette.text3)
            }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: approval.tool == "Bash" ? "terminal" : "doc.text").font(.system(size: 12)).foregroundStyle(Palette.text2)
                    .frame(height: 16)
                Text(approval.summary).font(Fonts.mono).foregroundStyle(Palette.text)
                    .lineLimit(6).textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Palette.bg, in: RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 8) {
                PrimaryButton(label: "Allow once") { model.answer(approval, in: session, allow: true) }
                    .keyboardShortcut(.return, modifiers: .command)
                SecondaryButton(label: session.isCollab ? "Allow \(session.provider.agent) for this session" : "Allow for this session") {
                    model.answer(approval, in: session, allow: true, forSession: true)
                }
                .help("Only \(session.provider.agent) gets this. Other models in the chat still ask.")
                Spacer()
                GhostButton(label: "Deny") { model.answer(approval, in: session, allow: false) }
            }
            TextField("Or type what it should do instead, and press Return", text: $instead.value)
                .textFieldStyle(.plain).font(Fonts.small).foregroundStyle(Palette.text)
                .onSubmit {
                    let note = instead.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !note.isEmpty else { return }
                    model.answer(approval, in: session, allow: false, note: note)
                }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.amber))
    }
}

struct ActivityLine: View {
    let since: Date
    let tokens: Int
    let activity: String
    var who: String? = nil

    var body: some View {
        // Harness's own: blue level bars, what it's doing (with a slow glow), then time and tokens.
        HStack(spacing: 8) {
            LevelBars(color: Palette.accent)
            if let who { Text(who).font(Fonts.smallStrong).foregroundStyle(Palette.text).lineLimit(1) }
            Glow(text: activity)
            TimelineView(.periodic(from: since, by: 1)) { ctx in
                Text(meta(ctx.date)).font(Fonts.small).foregroundStyle(Palette.text3).monospacedDigit().lineLimit(1)
            }
        }
        .frame(height: 20)
    }

    private func meta(_ now: Date) -> String {
        var p = [Self.elapsed(now.timeIntervalSince(since))]
        if tokens > 0 { p.append("\(tokens.formatted()) \(tokens == 1 ? "token" : "tokens")") }
        return p.joined(separator: " · ")
    }

    static func elapsed(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        return s < 60 ? "\(s)s" : "\(s / 60)m \(s % 60)s"
    }
}

/// A picture waiting to be sent: the picture itself, with × on hover to take it out.
private struct PictureTile: View {
    let url: URL
    let remove: () -> Void
    @StateObject private var hover = Box(false)
    var body: some View {
        let img = NSImage(contentsOf: url)
        let ratio = img.map { $0.size.width / max($0.size.height, 1) } ?? 1
        Group {
            if let img { Image(nsImage: img).resizable().aspectRatio(contentMode: .fill) } else { Palette.surface2 }
        }
        .frame(width: min(240, max(80, 120 * ratio)), height: 120)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
        .overlay(alignment: .topTrailing) {
            if hover.value {
                Button(action: remove) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.text)
                        .frame(width: 20, height: 20).background(Palette.surface2, in: Circle())
                        .overlay(Circle().strokeBorder(Palette.border))
                }
                .buttonStyle(.plain).padding(6).help("Remove")
            }
        }
        .onHover { hover.value = $0 }
        .onTapGesture { NSWorkspace.shared.open(url) }
        .help(url.lastPathComponent)
    }
}

private struct Composer: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @StateObject private var text = Box("")
    @StateObject private var open = Box<String?>(nil)   // which menu is open: add, access, model
    @StateObject private var slashPick = Box(0)          // highlighted row in the / menu
    @StateObject private var slashClosed = Box(false)    // Escape hides the / menu until you type again
    @StateObject private var mention = Box<Mention?>(nil)  // the model tagged with @, shown as a tag
    @StateObject private var inline = Box<[Mention]>([])   // the ones picked further into the sentence
    @StateObject private var mentionPick = Box(0)
    @StateObject private var mentionClosed = Box(false)
    private let dictation = Dictation.shared   // one microphone for the app
    @FocusState private var focused: Bool
    @StateObject private var pasteWatch = Box<Any?>(nil)
    @StateObject private var dropping = Box(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !slashItems.isEmpty {
                SlashMenu(items: slashItems, selected: min(slashPick.value, slashItems.count - 1)) { pickSlash($0) }
            }
            if !mentionItems.isEmpty {
                MentionMenu(items: mentionItems, selected: min(mentionPick.value, mentionItems.count - 1)) { pickMention($0, stay: $1) }
            }
            VStack(alignment: .leading, spacing: 8) {
                // Pictures show as themselves, a tile above the text, as in ChatGPT and Claude.
                let pictures = session.attachments.filter { Self.isImage($0) }
                if !pictures.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(pictures, id: \.self) { url in
                                PictureTile(url: url) { session.attachments.removeAll { $0 == url }; model.save(session) }
                            }
                        }
                        .padding(.top, 4)
                    }
                }
                let others = session.attachments.filter { !Self.isImage($0) }
                if !others.isEmpty {
                    Flow(spacing: 8) {
                        ForEach(others, id: \.self) { url in
                            HStack(spacing: 8) {
                                if Self.isImage(url), let img = NSImage(contentsOf: url) {
                                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                                        .frame(width: 20, height: 20).clipShape(RoundedRectangle(cornerRadius: 4))
                                } else {
                                    Image(systemName: Self.isImage(url) ? "photo" : "doc").font(.system(size: 10)).foregroundStyle(Palette.text2)
                                }
                                Text(url.lastPathComponent).font(Fonts.small).foregroundStyle(Palette.text).lineLimit(1)
                                Button { session.attachments.removeAll { $0 == url }; model.save(session) } label: {
                                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.text2)
                                }
                                .buttonStyle(.plain).help("Remove")
                            }
                            .padding(.horizontal, 8).frame(height: 24)
                            .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                if let id = session.replying, let quoted = session.messages.first(where: { $0.id == id }) {
                    ReplyBar(who: Self.who(quoted, in: session), text: quoted.text) { session.replying = nil }
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let m = mention.value {
                    ModelTag(name: m.stay ? "\(m.name) · joins" : m.name) { mention.value = nil }
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                        .help(m.stay ? "\(m.name) joins this chat and answers" : "\(m.name) answers this one message, then leaves")
                }
                TextField(mention.value.map { "Ask \($0.name)…" } ?? placeholder, text: $text.value, axis: .vertical)
                    .textFieldStyle(.plain).font(Fonts.body).foregroundStyle(Palette.text)
                    .lineLimit(1...10)
                    .overlay(alignment: .topLeading) { TagOverlay(text: text.value, typing: true) }
                    .focused($focused)
                    .onKeyPress(.return, phases: .down) { press in
                        if !mentionItems.isEmpty {
                            pickMention(mentionItems[min(mentionPick.value, mentionItems.count - 1)], stay: press.modifiers.contains(.shift)); return .handled
                        }
                        if press.modifiers.contains(.shift) || press.modifiers.contains(.option) { return .ignored }
                        if !slashItems.isEmpty, !text.value.hasSuffix(" ") { pickSlash(slashItems[min(slashPick.value, slashItems.count - 1)]); return .handled }
                        submit()
                        return .handled
                    }
                    .onKeyPress(.tab) {
                        if !mentionItems.isEmpty { pickMention(mentionItems[min(mentionPick.value, mentionItems.count - 1)], stay: false); return .handled }
                        guard !slashItems.isEmpty else { return .ignored }
                        pickSlash(slashItems[min(slashPick.value, slashItems.count - 1)]); return .handled
                    }
                    .onKeyPress(.downArrow) {
                        if !mentionItems.isEmpty { mentionPick.value = min(mentionPick.value + 1, mentionItems.count - 1); return .handled }
                        guard !slashItems.isEmpty else { return .ignored }
                        slashPick.value = min(slashPick.value + 1, min(slashItems.count, 60) - 1); return .handled
                    }
                    .onKeyPress(.upArrow) {
                        if !mentionItems.isEmpty { mentionPick.value = max(mentionPick.value - 1, 0); return .handled }
                        // ↑ in an empty bar brings back your last message, as in Claude Code and the terminal.
                        if text.value.isEmpty, slashItems.isEmpty, let last = session.messages.last(where: { $0.author == .you && !$0.text.isEmpty }) {
                            text.value = last.text; return .handled
                        }
                        guard !slashItems.isEmpty else { return .ignored }
                        slashPick.value = max(slashPick.value - 1, 0); return .handled
                    }
                    .onKeyPress(.delete) {
                        // Backspace on an empty line removes the tag.
                        guard text.value.isEmpty, mention.value != nil else { return .ignored }
                        mention.value = nil; return .handled
                    }
                    .onKeyPress(.escape) {
                        if !mentionItems.isEmpty { mentionClosed.value = true; return .handled }
                        if slashItems.isEmpty, session.replying != nil { session.replying = nil; return .handled }
                        guard !slashItems.isEmpty else { return .ignored }
                        slashClosed.value = true; return .handled
                    }
                    .onChange(of: text.value) { old, new in
                        slashPick.value = 0; slashClosed.value = false; mentionPick.value = 0; mentionClosed.value = false
                        // Starting to type starts the tool, so it's ready by the time you send.
                        if old.isEmpty && !new.isEmpty { model.prewarm(session) }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .focusComposer)) { _ in focused = true }
                    .onReceive(NotificationCenter.default.publisher(for: .fillComposer)) { n in
                        if let t = n.object as? String { text.value = t; focused = true }
                    }
                }
                .padding(.top, 4)
                controls
            }
            .padding(.leading, 16).padding(.trailing, 8).padding(.top, 12).padding(.bottom, 8)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(focused || dictation.listening || dropping.value ? Palette.accent : Palette.borderStrong))
            // Drop files or pictures on the message bar to attach them.
            .onDrop(of: [.fileURL, .image], isTargeted: $dropping.value) { providers in take(providers); return true }
            if let e = dictation.error { Text(e).font(Fonts.small).foregroundStyle(Palette.red) }
        }
        .frame(maxWidth: 720)
        .padding(.horizontal, 24).padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .onAppear {
            focused = true
            // ⌘V with a picture or files on the clipboard attaches them, as in Claude and ChatGPT.
            // Text pastes as before.
            pasteWatch.value = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                guard focused, e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                      e.charactersIgnoringModifiers == "v", pasteAttachments() else { return e }
                return nil
            }
        }
        .onDisappear { if let m = pasteWatch.value { NSEvent.removeMonitor(m) }; pasteWatch.value = nil }
        .background {
            // Keyboard shortcuts from Claude: ⌘⇧M permissions, ⌘⇧I model, ⌘U attach.
            Group {
                Button("") { open.value = "access" }.keyboardShortcut("m", modifiers: [.command, .shift])
                Button("") { open.value = "model" }.keyboardShortcut("i", modifiers: [.command, .shift])
                Button("") { attach() }.keyboardShortcut("u", modifiers: .command)
            }
            .opacity(0).allowsHitTesting(false)
        }
    }

    // MARK: The row under the text: + · permissions ……… model · mic · send

    private var controls: some View {
        HStack(spacing: 4) {
            if dictation.listening {
                HStack(spacing: 8) {
                    Circle().fill(Palette.red).frame(width: 8, height: 8)
                    Capsule().fill(Palette.accent).frame(width: 4 + CGFloat(dictation.level) * 28, height: 4)
                        .animation(.easeOut(duration: 0.1), value: dictation.level)
                    TimelineView(.periodic(from: dictation.started, by: 1)) { ctx in
                        Text("Listening · \(ActivityLine.elapsed(ctx.date.timeIntervalSince(dictation.started)))")
                            .font(Fonts.smallStrong).foregroundStyle(Palette.text).monospacedDigit()
                    }
                    Text("On this Mac").font(Fonts.small).foregroundStyle(Palette.text2)
                }
                .padding(.horizontal, 8).frame(height: 32)
                .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
                Spacer(minLength: 8)
                SecondaryButton(label: "Done talking", icon: "checkmark") { dictation.stop(); focused = true }
            } else {
                BarButton(icon: "plus", help: "Attach files, plan first, commands") { open.value = "add" }
                    .popover(isPresented: menu("add"), arrowEdge: .top) { addMenu }
                    .background(Color.clear.popover(isPresented: menu("tools"), arrowEdge: .top) { ToolsMenu(session: session) })
                BarButton(icon: "shield", label: session.isCollab ? (CollabAccessMenu.summary(session.synced.filter { !$0.once })?.name ?? "Mixed access") : session.access.name, chevron: true,
                          help: session.isCollab ? "What each model can do without asking (⌘⇧M)" : "What \(session.provider.agent) can do without asking (⌘⇧M)") { open.value = "access" }
                    .popover(isPresented: menu("access"), arrowEdge: .top) { accessMenu }
                Spacer(minLength: 8)
                if session.isCollab {
                    BarButton(label: targetName, chevron: true, help: "Who your message goes to") { open.value = "target" }
                        .popover(isPresented: menu("target"), arrowEdge: .top) { TargetMenu(session: session) { open.value = nil } }
                } else {
                    BarButton(label: modelName, detail: effortName, chevron: true, help: "Model and thinking (⌘⇧I)") { open.value = "model" }
                        .popover(isPresented: menu("model"), arrowEdge: .top) { ModelPicker(session: session) }
                }
                BarButton(icon: "mic", help: "Dictate") {
                    dictation.start(base: text.value) { text.value = $0 }
                }
            }
            sendButton
        }
    }

    @ViewBuilder private var sendButton: some View {
        if session.isWorking && empty && !dictation.listening {
            Button { model.stop(session) } label: {
                Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.onColor)
                    .frame(width: 32, height: 32).background(Palette.accentFill, in: Circle())
            }
            .buttonStyle(.plain).keyboardShortcut(.cancelAction).help("Stop (esc)")
        } else {
            Button(action: submit) {
                Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.onColor)
                    .frame(width: 32, height: 32).background(Palette.accentFill, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(empty && session.attachments.isEmpty)
            .help(session.isWorking ? "Queue for when \(session.provider.agent) finishes" : "Send")
        }
    }

    // MARK: Menus

    private var addMenu: some View {
        MenuList(width: 260) {
            MenuItem(icon: "photo", title: "Files or photos", key: "⌘U") { close(); attach() }
            MenuItem(icon: "folder", title: "Folder") { close(); model.chooseFolder(for: session) }
            MenuDivider()
            MenuItem(icon: "checklist", title: "Plan first", subtitle: "Agree a plan before any changes", checked: session.access == .plan) {
                close(); model.setAccess(session, session.access == .plan ? .ask : .plan)
            }
            MenuItem(icon: "command", title: "Commands", key: "/") { close(); text.value = "/" + text.value; focused = true }
            if session.provider == .claude || session.members.contains(where: { $0.provider == .claude }) {
                MenuItem(icon: "powerplug", title: "Tools for this chat", subtitle: session.tools.isLean ? "Some turned off" : "Connections, plugins, extras") {
                    close()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { open.value = "tools" }
                }
            } else {
                MenuItem(icon: "powerplug", title: "Connections") { close(); model.showDetails = true }
            }
        }
    }

    @ViewBuilder private var accessMenu: some View {
        if session.isCollab {
            CollabAccessMenu(session: session) { close() }
        } else {
            soloAccessMenu
        }
    }

    private var soloAccessMenu: some View {
        let fullAllowed = UserDefaults.standard.bool(forKey: "allowFullAccess")
        return MenuList(width: 320) {
            Text("What \(session.provider.agent) can do without asking").font(Fonts.small).foregroundStyle(Palette.text2)
                .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 8)
            ForEach([Access.ask, .acceptEdits, .plan, .auto], id: \.self) { a in
                MenuItem(title: a.name, subtitle: a.hint, checked: session.access == a) { close(); model.setAccess(session, a) }
            }
            MenuDivider()
            MenuItem(title: Access.full.name, subtitle: fullAllowed ? Access.full.hint : "Turn on in Settings › Permissions",
                     checked: session.access == .full, enabled: fullAllowed) { close(); model.setAccess(session, .full) }
        }
    }

    private func menu(_ id: String) -> Binding<Bool> {
        .init(get: { open.value == id }, set: { if !$0 && open.value == id { open.value = nil } })
    }
    private func close() { open.value = nil }

    private func add(_ urls: [URL]) {
        let new = urls.filter { !session.attachments.contains($0) }
        guard !new.isEmpty else { return }
        session.attachments += new
        model.save(session)
    }

    /// Where pictures pasted or dropped without a file are kept.
    private static func keep(_ image: NSImage) -> URL? {
        guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return nil }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Harness/Pasted")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        var url = dir.appendingPathComponent("Pasted image \(f.string(from: Date())).png")
        if FileManager.default.fileExists(atPath: url.path) { url = dir.appendingPathComponent("Pasted image \(UUID().uuidString.prefix(6)).png") }
        return (try? png.write(to: url)) != nil ? url : nil
    }

    /// Attaches what's on the clipboard if it's files or a picture. False leaves the paste to the text field.
    private func pasteAttachments() -> Bool {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            add(urls); return true
        }
        // A picture with no text alongside: a screenshot, or an image copied from a page or app.
        guard pb.string(forType: .string) == nil, let image = NSImage(pasteboard: pb), let url = Self.keep(image) else { return false }
        add([url]); return true
    }

    private func take(_ providers: [NSItemProvider]) {
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { add([url]) } }
                }
            } else if p.canLoadObject(ofClass: NSImage.self) {
                _ = p.loadObject(ofClass: NSImage.self) { img, _ in
                    guard let img = img as? NSImage else { return }
                    DispatchQueue.main.async { if let url = Self.keep(img) { add([url]) } }
                }
            }
        }
    }

    private func attach() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return }
        session.attachments += panel.urls.filter { !session.attachments.contains($0) }
        model.save(session)
    }

    static func isImage(_ url: URL) -> Bool { ["png", "jpg", "jpeg", "gif", "webp", "heic"].contains(url.pathExtension.lowercased()) }

    // MARK: Text

    /// The / menu shows while the message is just "/" plus a name being typed.
    private var slashItems: [SlashCommand] {
        let t = text.value
        // Claude Code's commands and skills, or GPT's skills from Codex.
        guard t.hasPrefix("/"), !slashClosed.value, !t.contains(where: { $0.isWhitespace }) else { return [] }
        return SlashMenu.matches(model.commands(for: session.provider), query: String(t.dropFirst()))
    }

    /// "…@gp" at the end of what you're typing: the @ menu, filtered.
    private var mentionQuery: String? {
        guard !mentionClosed.value,
              let r = text.value.range(of: #"(^|\s)@[A-Za-z]*$"#, options: .regularExpression) else { return nil }
        return String(text.value[r]).trimmingCharacters(in: .whitespaces).dropFirst().description
    }
    private var mentionItems: [Mention] {
        guard let q = mentionQuery else { return [] }
        return Mention.matches(Mention.options(for: session) { p in
            UsagePanel.tightest(model.usage(for: p)).map { "\($0.0)% left" }
        }, query: q)
    }
    private func pickMention(_ m: Mention, stay: Bool) {
        guard !m.here else { return }
        if let r = text.value.range(of: #"@[A-Za-z]*$"#, options: .regularExpression) { text.value.removeSubrange(r) }
        var m = m; m.stay = stay && m.member == nil && !m.everyone
        // First in the message: a tag in front, and it goes straight to that model. Further in: it stays in the sentence.
        if empty, mention.value == nil { mention.value = m } else { text.value += "@\(m.name) "; inline.value.append(m) }
        focused = true
        if m.member == nil && !m.everyone { model.warmGuest(m.model, in: session) }
    }

    private func pickSlash(_ c: SlashCommand) {
        text.value = "/" + c.name + " "
        slashClosed.value = true
        focused = true
    }

    /// Who a message is from, as the reply bar names them.
    static func who(_ m: ChatMessage, in s: Session) -> String {
        m.author == .you ? "yourself" : m.speaker.map { Provider.of($0).agent } ?? s.provider.agent
    }

    private var placeholder: String {
        if let id = session.replying, let quoted = session.messages.first(where: { $0.id == id }) {
            return quoted.author == .you ? "Add to your message…" : "Reply to \(Self.who(quoted, in: session))…"
        }
        if session.isCollab {
            let to = session.target.flatMap { t in session.members.first { $0.id == t } } ?? session.members.first { $0.role == .lead }
            let name = to.map { MemberChips.label($0, in: session) } ?? "the Lead"
            if session.target == nil { return session.isWorking ? "Queue a message for the team…" : "Message the team… (@ to ask one model)" }
            return session.isWorking ? "Queue a message for when they finish…" : "Message \(name)… (@ to tag someone, @Everyone for all)"
        }
        return session.isWorking ? "Queue a message for when \(session.provider.agent) finishes…" : "Message \(session.provider.agent)… (@\(session.provider == .openai ? "Claude" : "GPT") to ask another model)"
    }
    private var targetName: String {
        session.target.flatMap { t in session.members.first { $0.id == t } }.map { "To \(MemberChips.label($0, in: session))" } ?? "To Lead"
    }
    private var modelName: String { ModelChoice.displayName(nil, fallback: session.model) }
    private var effortName: String { ModelChoice.efforts(for: session.model).first { $0.0 == session.effort }?.1 ?? session.effort }
    private var empty: Bool { text.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func submit() {
        if dictation.listening { dictation.stop() }
        let t = text.value
        guard !empty || !session.attachments.isEmpty else { return }
        text.value = ""
        // Picked models that aren't here yet come in with the message, if their tag is still in it.
        let tagged = TagOverlay.tags(in: t).map(\.name)
        for m in inline.value where m.member == nil && !m.everyone && m.model != mention.value?.model && tagged.contains(m.name)
            && !session.members.contains(where: { $0.model == m.model }) { model.invite(m.model, to: session, once: !m.stay) }
        inline.value = []
        if let m = mention.value {
            mention.value = nil
            if m.member == nil && !m.everyone { model.invite(m.model, to: session, once: !m.stay) }
            model.send("@\(m.name) " + t, in: session)
            return
        }
        model.send(t, in: session)
    }
}

extension Notification.Name {
    static let focusComposer = Notification.Name("focusComposer")
    static let fillComposer = Notification.Name("fillComposer")    // an edited message's words, back in the bar
}

/// Above the message box while replying: who and what you're replying to, and × to drop it.
private struct ReplyBar: View {
    let who: String
    let text: String
    let close: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1).fill(Palette.accent).frame(width: 2, height: 32)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Image(systemName: "arrowshape.turn.up.left").font(.system(size: 10)).foregroundStyle(Palette.text2)
                    Text(who == "yourself" ? "Replying to yourself" : "Replying to \(who)").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                }
                Text(text.replacingOccurrences(of: "\n", with: " ")).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 8)
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.text2)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Don't reply (Esc)")
        }
        .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 8)
        .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// A quiet button in the message bar: icon and/or label, optional chevron.
private struct BarButton: View {
    var icon: String?
    var label: String?
    var detail: String?
    var chevron = false
    let help: String
    let action: () -> Void
    @StateObject private var hover = Box(false)

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).font(.system(size: 13)).foregroundStyle(Palette.text2) }
                if let label { Text(label).font(Fonts.smallStrong).foregroundStyle(icon == nil ? Palette.text : Palette.text2) }
                if let detail { Text(detail).font(Fonts.small).foregroundStyle(Palette.text2) }
                if chevron { Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.text2) }
            }
            .padding(.horizontal, 8).frame(minWidth: 32, minHeight: 32)
            .background(hover.value ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.value = $0 }
        .help(help)
    }
}


// MARK: Menus in our own style (popovers), shared by the bar and Settings.

struct MenuList<Content: View>: View {
    var width: CGFloat = 280
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(8).frame(width: width, alignment: .leading)
            .background(Palette.surface)
    }
}

struct MenuItem: View {
    var icon: String?
    let title: String
    var subtitle: String?
    var key: String?
    var checked = false
    var enabled = true
    var red = false              // for the one item that deletes
    let action: () -> Void
    @StateObject private var hover = Box(false)

    var body: some View {
        Button(action: action) {
            HStack(alignment: subtitle == nil ? .center : .top, spacing: 12) {
                if let icon { Image(systemName: icon).font(.system(size: 13)).foregroundStyle(red ? Palette.red : Palette.text2).frame(width: 16, height: 16) }
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(Fonts.smallStrong).foregroundStyle(!enabled ? Palette.text3 : red ? Palette.red : Palette.text)
                    if let subtitle { Text(subtitle).font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 8)
                if let key { Text(key).font(Fonts.small).foregroundStyle(Palette.text3) }
                if checked { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.accent) }
            }
            .padding(8)
            .background(hover.value && enabled ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hover.value = $0 }
    }
}

struct MenuDivider: View {
    var body: some View { Rectangle().fill(Palette.border).frame(height: 1).padding(.vertical, 4) }
}

private struct ModelPicker: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @StateObject private var browsing = Box<Provider?>(nil)   // the company whose models show; nil = this chat's
    @StateObject private var companies = Box(false)           // the company list is open
    private var shown: Provider { browsing.value ?? session.provider }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Avatar(provider: shown)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Text(shown.name).font(Fonts.bodyStrong).foregroundStyle(Palette.text)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.text2)
                            .rotationEffect(.degrees(companies.value ? 180 : 0))
                    }
                    Text(usageLine(shown)).font(Fonts.small).foregroundStyle(Palette.text2)
                }
                Spacer()
            }
            .padding(8)
            .background(companies.value ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .onTapGesture { companies.value.toggle() }
            .help("Switch company")
            if companies.value {
                // Pick the company first; its models then replace this list.
                ForEach([Provider.claude, .openai, .grok], id: \.self) { p in
                    let ready = true
                    Button { browsing.value = p; companies.value = false } label: {
                        HStack(spacing: 12) {
                            Avatar(provider: p, size: 24).opacity(ready ? 1 : 0.5)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(p.name).font(Fonts.smallStrong).foregroundStyle(ready ? Palette.text : Palette.text3)
                                Text(ready ? companyLine(p) : "Coming soon").font(Fonts.small).foregroundStyle(ready ? Palette.text2 : Palette.text3)
                            }
                            Spacer()
                            if p == shown { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.accent) }
                        }
                        .padding(8).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!ready)
                }
                Text(session.messages.isEmpty ? "Pick a company, then its model." : "Switching company carries this chat over.")
                    .font(Fonts.small).foregroundStyle(Palette.text3).padding(.horizontal, 8).padding(.vertical, 8)
            } else {
            divider
            ForEach(ModelChoice.list(for: shown)) { m in
                Button { model.setModel(session, model: m.id) } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(m.name).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                            Text(m.hint).font(Fonts.small).foregroundStyle(Palette.text2)
                        }
                        Spacer()
                        if session.model == m.id {
                            Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.accent)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(session.model == m.id ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            // Thinking and defaults belong to this chat's model; looking at another company's list,
            // a model has to be picked first.
            if shown == session.provider {
            divider
            section("Thinking")
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 0) {
                    ForEach(ModelChoice.efforts(for: session.model), id: \.0) { id, name in
                        let on = session.effort == id
                        Button { model.setModel(session, effort: id) } label: {
                            Text(name).font(Fonts.smallStrong).foregroundStyle(on ? Palette.text : Palette.text2)
                                .frame(maxWidth: .infinity).frame(height: 32)
                                .background(on ? Palette.surface : .clear, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(on ? Palette.borderStrong : .clear))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
                Text("More thinking gives better answers, but slower and uses more of your limit.")
                    .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12).padding(.bottom, 8)
            divider
            HStack {
                Text("Applies to this session").font(Fonts.small).foregroundStyle(Palette.text2)
                Spacer()
                GhostButton(label: "Make default") {
                    model.defaultModel = session.model
                    model.defaultEffort = session.effort
                }
            }
            .padding(.leading, 12).padding(.top, 8)
            } else {
                Text("Pick a model to switch this chat to \(shown.agent).").font(Fonts.small).foregroundStyle(Palette.text3)
                    .padding(.horizontal, 12).padding(.vertical, 8)
            }
            }
        }
        .padding(8)
        .frame(width: 368)   // room for six thinking levels (GPT goes to Ultra) without squeezing
        .background(Palette.surface)
    }

    private func usageLine(_ p: Provider) -> String {
        let tool = "via \(p.tool)"
        guard let (left, window) = UsagePanel.tightest(model.usage(for: p)) else { return tool }
        return "\(left)% left · \(window) · \(tool)"
    }

    private func companyLine(_ p: Provider) -> String {
        guard let (left, _) = UsagePanel.tightest(model.usage(for: p)) else { return p.tool }
        return "\(p.tool) · \(left)% left"
    }
    private var divider: some View { Rectangle().fill(Palette.border).frame(height: 1).padding(.vertical, 0) }
    private func section(_ s: String) -> some View {
        Text(s).font(Fonts.smallStrong).foregroundStyle(Palette.text2).padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 8)
    }
}

/// Messages waiting to send, in order.
private struct QueuedList: View {
    let session: Session
    @Environment(AppModel.self) private var model

    var body: some View {
        ForEach(Array(session.queued.enumerated()), id: \.offset) { i, q in
            QueuedRow(message: q, label: ChatView.queuedLabel(i, q, in: session),
                      sendNow: { model.sendNow(i, in: session) }, remove: { model.removeQueued(i, in: session) })
        }
    }
}

/// A message you sent while Claude was working. It sits in the chat like any other,
/// faded until Claude reads it. Send now stops the current reply and sends it straight away.
private struct QueuedRow: View {
    let message: QueuedMessage
    let label: String
    let sendNow: () -> Void
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if let files = message.files { Attached(files: files) }
            if !message.text.isEmpty { HStack {
                Spacer(minLength: 80)
                Text(message.text).font(Fonts.body).foregroundStyle(Palette.text2).lineHeight(14, 20)
                    .textSelection(.enabled)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.borderStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            } }
            HStack(spacing: 12) {
                Text(label).font(Fonts.small).foregroundStyle(Palette.text3)
                Button(message.held == true ? "Send" : "Send now", action: sendNow).buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.accent)
                    .help(message.held == true ? "Send this now" : "Stop the current reply and send this now")
                Button("Remove", action: remove).buttonStyle(.plain).font(Fonts.small).foregroundStyle(Palette.text2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// Files you attached: pictures as thumbnails, everything else as a named chip.
private struct Attached: View {
    let files: [String]
    private static let pictures: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp"]

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(files, id: \.self) { f in
                if Self.pictures.contains((f as NSString).pathExtension.lowercased()) {
                    ImageBlock(path: f, maxWidth: 240)
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "doc").font(.system(size: 11)).foregroundStyle(Palette.text2)
                        Text((f as NSString).lastPathComponent).font(Fonts.small).foregroundStyle(Palette.text).lineLimit(1)
                    }
                    .padding(.horizontal, 12).frame(height: 28)
                    .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
                    .onTapGesture { NSWorkspace.shared.open(URL(fileURLWithPath: f)) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
