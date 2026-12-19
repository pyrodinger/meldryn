import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    /// What happens to a waiting message next.
    static func queuedLabel(_ i: Int, _ q: QueuedMessage, in s: Session) -> String {
        if let m = q.recipient {
            return (q.held == true ? "On hold · " : "To ") + m.displayName
        }
        if q.held == true { return "On hold" }
        if i > 0 { return "Sends after the one above" }
        return "\(s.who) gets this when it finishes"
    }

    @Environment(AppModel.self) private var model
    let session: Session

    @AppStorage("confirmStop") private var confirmStop = true
    @StateObject private var stopAlert = Box(false)
    @StateObject private var video = Box<URL?>(nil)
    @StateObject private var canGoBack = Box(false)

    var body: some View {
        VStack(spacing: 0) {
            let empty = session.messages.isEmpty && !session.isWorking && session.queued.isEmpty && session.chatState.handoff == nil
            if empty {
                Header(session: session)
                Spacer(minLength: 8)
                Text("What are we making?").font(Font.custom("Geist", size: 24).weight(.medium))
                    .foregroundStyle(Palette.text).frame(height: 28).padding(.bottom, 28)
            } else {
                Conversation(session: session, canGoBack: $canGoBack.value)
            }
            ToolHintSlot(session: session)
            if !empty { LongChatHint(session: session) }
            Composer(session: session)
            if empty {
                if session.attachments.isEmpty && !session.draftText.contains("\n") {
                    FirstChatStarters(session: session)
                        .opacity(session.hasDraft ? 0 : 1)
                        .allowsHitTesting(!session.hasDraft).accessibilityHidden(session.hasDraft)
                }
                Spacer(minLength: 8)
            }
        }
        .frame(maxWidth: .infinity)
        .disabled(video.value != nil)
        .overlay {
            if let url = video.value { VideoLayer(url: url) { video.value = nil }.id(url) }
        }
        .onReceive(NotificationCenter.default.publisher(for: VideoPreview.requested)) { event in
            if model.selected === session, let url = event.object as? URL { video.value = url }
        }
        .onReceive(NotificationCenter.default.publisher(for: .stopCurrentReply)) { n in
            guard n.object as? UUID == session.id, session.isWorking else { return }
            if confirmStop { stopAlert.value = true } else { model.stop(session) }
        }
        .onKeyPress(.escape) {
            if video.value != nil { video.value = nil; return .handled }
            guard !PictureViewer.shared.isOpen, !session.stopping,
                  NSApp.keyWindow?.sheetParent == nil, NSApp.keyWindow?.attachedSheet == nil,
                  !model.modalPresented,
                  Workspace.shared.sheet == nil, session.replying == nil else { return .ignored }
            if session.showBookmarks && !model.focusMode {
                session.showBookmarks = false
                return .handled
            }
            if canGoBack.value {
                NotificationCenter.default.post(name: .returnToReading, object: nil)
                return .handled
            }
            guard session.isWorking else { return .ignored }
            if confirmStop { stopAlert.value = true } else { model.stop(session) }
            return .handled
        }
        .alert("Stop this reply?", isPresented: $stopAlert.value) {
            Button("Keep working", role: .cancel) {}
            Button("Stop", role: .destructive) { if session.isWorking { model.stop(session) } }
        }
        .onChange(of: session.isWorking) {
            guard !session.isWorking else { return }
            stopAlert.value = false
            guard video.value == nil, !PictureViewer.shared.isOpen else { return }
            LocalPreview.revealResult(in: session, model: model)
        }
        // File paths in replies open in your editor, at the line when there is one.
        .environment(\.openURL, OpenURLAction { url in
            if VideoPreview.supports(url) { VideoPreview.show(url); return .handled }
            if let page = LocalPreview.page(url) {
                LocalPreview.open(page, in: session, model: model)
                return .handled
            }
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
        HStack(spacing: 6) {
            if !model.sidebarVisible {
                Button { model.toggleSidebar() } label: {
                    Image(systemName: "sidebar.left").frame(width: 30, height: 30).contentShape(Rectangle())
                }.accessibilityLabel("Show sidebar").help("Show sidebar")
                Button { model.newSession() } label: {
                    Image(systemName: "square.and.pencil").frame(width: 30, height: 30).contentShape(Rectangle())
                }.accessibilityLabel("New chat").help("New chat")
            }
            let fresh = session.messages.isEmpty && !session.titled && !session.isCollab && session.folder == model.scratch
            if fresh {
                Text("New chat").foregroundStyle(Palette.text)
            } else {
                ActionPopover(width: 256) {
                    HStack(spacing: 5) {
                        Text(session.title).foregroundStyle(Palette.text).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .medium)).frame(width: 12)
                    }
                    .frame(height: 30)
                } content: { close in
                    ChatActions(session: session, close: close)
                }
                .help(session.folder.path)
                .accessibilityLabel("Chat actions, \(session.title)")
            }
            Spacer(minLength: 0)
            if !model.detailsVisible || model.panelTab != .overview {
                MemberChips(session: session).fixedSize()
            }
            let shared = model.sharedChatIDs.contains(session.id)
            if shared || !session.messages.isEmpty {
                Button { model.shareChat(session) } label: {
                    Image(systemName: shared ? "link" : "square.and.arrow.up")
                        .foregroundStyle(shared ? Palette.accent : Palette.text2)
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }
                .help(shared ? "Manage shared link" : "Share chat")
                .accessibilityLabel(shared ? "Manage shared link" : "Share chat")
            }
            if !model.detailsVisible { DetailsToggle() }
        }
        .buttonStyle(.plain).font(Fonts.panel.weight(.medium)).foregroundStyle(Palette.text2)
        .padding(.leading, model.sidebarVisible ? 17 : 80).padding(.trailing, 11)
        .frame(height: 38).padding(.top, 1)
    }
}

struct ChatActions: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let close: () -> Void
    @StateObject private var showingTeam = Box(false)
    @StateObject private var inviting = Box(false)

    var body: some View {
        VStack(spacing: 0) {
            MenuItem(icon: "magnifyingglass", title: "Find in chat", key: "⌘F") {
                close()
                NotificationCenter.default.post(name: .findInConversation, object: nil)
            }
            MenuItem(icon: "bookmark", title: "Bookmarks") { close(); model.focusMode = false; session.showBookmarks = true }
            if session.members.filter({ !$0.once }).count > 1 {
                MenuItem(icon: "person.2", title: "Manage team") { showingTeam.value = true }
                    .popover(isPresented: $showingTeam.value) {
                        TeamRoster(session: session) {
                            showingTeam.value = false
                            DispatchQueue.main.async { inviting.value = true }
                        }
                    }
                    .popover(isPresented: $inviting.value) { InviteMenu(session: session) { inviting.value = false } }
            }
            MenuItem(icon: "arrow.up.to.line", title: "Go to first message") {
                close()
                session.jumpTarget = session.visibleMessages.first?.id
            }
            if let m = session.messages.last(where: { $0.report != nil }) {
                MenuItem(icon: "doc.text", title: "Latest team report") { close(); session.jumpTarget = m.id }
            }
            LinkedChats(session: session, close: close)
            MenuDivider()
            MenuItem(icon: "folder", title: "Move to project…") { close(); Workspace.shared.sheet = .move(session.id) }
            MenuItem(icon: "bell", title: "Notifications…") { close(); Workspace.shared.sheet = .notifications(session.id) }
            ShareMenuItem(session: session, close: close)
            MenuItem(icon: "square.and.arrow.down", title: "Export…") { close(); Workspace.shared.sheet = .export(session.id) }
            MenuDivider()
            MenuItem(icon: "viewfinder", title: model.focusMode ? "Exit focus mode" : "Focus mode", key: "⇧⌘F") {
                close()
                model.focusMode.toggle()
            }
            if session.folder != model.scratch {
                MenuItem(icon: "folder", title: "Show folder in Finder") {
                    close()
                    NSWorkspace.shared.open(session.folder)
                }
            }
        }
    }
}

/// Only the transcript's own user scrolls can pause following. Live rows,
/// handoffs and the composer all move the document during layout, too.
private struct TranscriptScroll: NSViewRepresentable {
    let following: Box<Bool>
    let topInset: CGFloat
    let read: () -> Void

    final class Probe: NSView {
        weak var following: Box<Bool>?
        var topInset: CGFloat = 0
        var read: (() -> Void)?
        private var pending = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard window != nil, let scroll = enclosingScrollView, let doc = scroll.documentView else { return }
            center.addObserver(self, selector: #selector(scrolled(_:)),
                               name: NSScrollView.didLiveScrollNotification, object: scroll)
            for view in [doc, scroll.contentView] {
                view.postsFrameChangedNotifications = true
                center.addObserver(self, selector: #selector(resized),
                                   name: NSView.frameDidChangeNotification, object: view)
            }
            resized()
        }

        @objc private func scrolled(_ notification: Notification) {
            guard let scroll = enclosingScrollView, let doc = scroll.documentView else { return }
            let atEnd = doc.bounds.maxY - scroll.documentVisibleRect.maxY <= 2
            if following?.value != atEnd { following?.value = atEnd }
            if atEnd { read?() }
        }

        // Lazy rows and the composer can settle in separate layout passes.
        // Coalesce each pass and recheck intent in case the reader moved away.
        @objc func resized() {
            guard !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pending = false
                guard let scroll = self.enclosingScrollView, let doc = scroll.documentView else { return }
                let visible = scroll.documentVisibleRect
                if doc.bounds.height <= visible.height - self.topInset + 1 {
                    if self.following?.value == false { self.following?.value = true; self.read?() }
                } else if self.following?.value == true, doc.bounds.maxY > visible.maxY + 1 {
                    doc.scroll(NSPoint(x: visible.minX, y: doc.bounds.maxY - visible.height))
                }
            }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        view.following = following
        view.read = read
        // SwiftUI changes the clip origin when a pinned control opens, even
        // when neither the document nor the viewport actually resizes.
        if view.topInset != topInset {
            view.topInset = topInset
            view.resized()
        }
    }
}

private struct Conversation: View {
    private static let rowSpacing: CGFloat = 24
    private static let endSpace: CGFloat = 33
    @Environment(AppModel.self) private var model
    let session: Session
    @Binding var canGoBack: Bool
    /// Follow the reply as it streams, but only while you're at the bottom; scrolling up to read stops the follow.
    @StateObject private var following = Box(true)
    // Keep steps that streamed while this conversation was open readable after completion.
    @StateObject private var readingSince = Box(Date())
    @AppStorage("showKeyboardFocus") private var showKeyboardFocus = false
    @StateObject private var overflows = Box(false)
    @StateObject private var viewport = Box<CGFloat>(0)
    @StateObject private var pinned = Box<CGFloat>(0)
    private var room: CGFloat { max(0, viewport.value - pinned.value) }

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

    /// More than one model has spoken (or could): replies carry names.
    private var named: Bool {
        if session.isCollab { return true }
        var first: Substring?
        for m in session.messages where m.author == .claude {
            if m.role != nil { return true }
            let who = m.agent.split(separator: " ").first   // "Opus", whichever version
            if let first, first != who { return true }
            first = who
        }
        return session.isWorking && first != nil && first.map(String.init) != ModelChoice.family(session.model)
    }

    private func show(_ i: Int, _ proxy: ScrollViewProxy) {
        let m = matches
        guard !m.isEmpty else { return }
        pick.value = (i % m.count + m.count) % m.count
        jump(m[pick.value], proxy)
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
                .onKeyPress(.escape) { finding.value = false; query.value = ""; revealedStep.value = nil; return .handled }
            if !query.value.isEmpty {
                Text(m.isEmpty ? "No results" : "\(pick.value + 1) of \(m.count)").font(Fonts.small).foregroundStyle(Palette.text2).monospacedDigit()
            }
            Button { show(pick.value - 1, proxy) } label: { Image(systemName: "chevron.up").font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24) }
                .buttonStyle(.plain).foregroundStyle(Palette.text2).disabled(m.isEmpty).help("Previous (⇧↩)")
                .keyboardShortcut(.return, modifiers: .shift)
            Button { show(pick.value + 1, proxy) } label: { Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24) }
                .buttonStyle(.plain).foregroundStyle(Palette.text2).disabled(m.isEmpty).help("Next (↩)")
            Button { finding.value = false; query.value = ""; revealedStep.value = nil } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24) }
                .buttonStyle(.plain).foregroundStyle(Palette.text2).help("Close (Esc)")
        }
        .padding(.leading, 12).padding(.trailing, 4).frame(width: 360, height: 40)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.borderStrong))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        .padding(12)
    }

    @AppStorage("reduceMotion") private var reduceMotion = false
    @AppStorage("announceReplies") private var announce = true
    @StateObject private var top = Box<UUID?>(nil)
    @StateObject private var back = Box<UUID?>(nil)
    @StateObject private var editing = Box<ChatMessage?>(nil)
    @StateObject private var revealedStep = Box<UUID?>(nil)
    @StateObject private var expanded = Box(false)
    @StateObject private var restored = Box(false)
    @StateObject private var tailJump = Box<UUID?>(nil)

    private var prompts: [ChatMessage] { session.messages.filter { $0.author == .you && $0.checkIn == nil } }

    private func scroll<ID: Hashable>(_ id: ID, proxy: ScrollViewProxy, anchor: UnitPoint = .top) {
        withAnimation(Motion.reduced ? nil : .easeOut(duration: 0.16)) { proxy.scrollTo(id, anchor: anchor) }
    }

    private func jump(_ id: UUID, _ proxy: ScrollViewProxy, remember: Bool = true) {
        guard let message = session.messages.first(where: { $0.id == id }), !session.isDismissed(message) else { return }
        if remember && back.value == nil { back.value = top.value }
        tailJump.value = nil
        following.value = false
        revealedStep.value = message.step == nil ? nil : id
        if id == session.visibleMessages.first?.id, !finding.value, session.chatState.continuedFrom != nil,
           ContinuationBrief.read(session)?.recap.isEmpty == false {
            scroll("recap", proxy: proxy)
        } else if id == session.visibleMessages.last?.id {
            // Lazy row estimates change during a long animated jump. Resolve the
            // last row directly, keeping the start of a long reply in view.
            tailJump.value = id
            withAnimation(nil) { proxy.scrollTo(id, anchor: .top) }
        } else {
            scroll(id, proxy: proxy)
        }
    }

    private func request(_ id: String, _ proxy: ScrollViewProxy) {
        if back.value == nil { back.value = top.value }
        following.value = false
        scroll(id, proxy: proxy, anchor: .center)
    }

    private func toEnd(_ proxy: ScrollViewProxy) {
        tailJump.value = nil
        following.value = true
        back.value = nil
        revealedStep.value = nil
        withAnimation(nil) { proxy.scrollTo("end", anchor: .bottom) }
        markRead()
    }

    private func markRead() {
        if session.chatState.firstUnread != nil || session.chatState.anchor != nil {
            session.chatState.firstUnread = nil
            session.chatState.anchor = nil
            model.save(session)
        }
    }

    private func savePlace() {
        guard restored.value else { return }
        session.chatState.anchor = following.value ? nil : top.value
        model.save(session)
    }

    private func restore(_ proxy: ScrollViewProxy) {
        guard !restored.value else { return }
        let id = session.jumpTarget ?? session.chatState.anchor ?? session.chatState.firstUnread
        let pending = session.requestTarget
        session.jumpTarget = nil
        session.requestTarget = nil
        if let pending { request(pending, proxy) }
        else if let id { jump(id, proxy, remember: false) }
        restored.value = true
    }

    private func changed(_ oldCount: Int) {
        if !following.value, session.chatState.firstUnread == nil, oldCount < session.messages.count {
            session.chatState.firstUnread = session.messages.dropFirst(oldCount).first { $0.author == .claude }?.id
        }
        if announce, let m = session.messages.last, m.author == .claude, m.part != true, NSApp.isActive {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: "\(m.agent) replied", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    private func handle(_ key: KeyPress, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        let up = key.key == .upArrow
        if key.modifiers.contains(.command) {
            if up, let first = session.visibleMessages.first { jump(first.id, proxy) } else { toEnd(proxy) }
            return .handled
        }
        guard key.modifiers.contains(.option),
              let i = session.messages.firstIndex(where: { $0.id == top.value }) else { return .ignored }
        let m = up ? session.messages[..<i].last { $0.author == .you } : session.messages.dropFirst(i + 1).first { $0.author == .you }
        if let m { jump(m.id, proxy) } else if !up { toEnd(proxy) }
        return .handled
    }

    private func toggleBookmark(_ id: UUID) {
        if session.bookmarks.contains(id) { session.bookmarks.remove(id) }
        else { session.bookmarks.insert(id) }
        model.save(session)
    }

    @ViewBuilder private func menu(_ m: ChatMessage) -> some View {
        Button("Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(m.text, forType: .string)
        }.disabled(m.text.isEmpty)
        Button(session.bookmarks.contains(m.id) ? "Remove bookmark" : "Bookmark") { toggleBookmark(m.id) }
        Button("Remind me…") { Workspace.shared.sheet = .remind(session.id, m.id) }
        if m.author == .you && m.linked != true {
            Button("Edit in new branch…") { editing.value = m }.disabled(!LongChat.betweenTasks(session))
        }
        if m.author == .claude {
            Button("Reply") { session.replying = m.id; NotificationCenter.default.post(name: .focusComposer, object: nil) }
        }
        if m.step != nil {
            Button(expanded.value ? "Collapse all steps" : "Expand all steps") {
                if expanded.value { readingSince.value = Date() }
                expanded.value.toggle()
            }
        }
    }

    private func divider(_ title: String, accent: Bool = false) -> some View {
        HStack(spacing: 12) {
            Rectangle().frame(height: 1)
            Text(title).font(Fonts.small).fixedSize()
            Rectangle().frame(height: 1)
        }.foregroundStyle(accent ? Palette.accent : Palette.text3.opacity(0.75))
    }

    private func cell(_ original: ChatMessage, named: Bool, date: Bool, found: Bool, proxy: ScrollViewProxy) -> some View {
        var m = original
        if m.author == .you, m.id == session.messages.first?.id {
            m.text = LongChat.visibleSummary(m.text, parent: session.chatState.continuedFrom)
        }
        return VStack(alignment: .leading, spacing: 14) {
            if date { divider(m.date.formatted(date: .abbreviated, time: .omitted)) }
            if m.id == session.chatState.firstUnread { divider("New replies", accent: true) }
            HStack(alignment: .top, spacing: 8) {
                if m.isUsageNotice {
                    UsageNoticeLine(message: m) { model.dismissUsageNotice(m, in: session) }
                } else {
                    teamRow(m, proxy) {
                        MessageRow(message: m, folder: session.folder, named: named,
                                   isLast: m.id == session.lastNonAdvisory?.id && !session.isWorking,
                                   canRetry: session.chatState.handoff == nil || m.error != nil || m.stopped ||
                                       (m.id == session.lastNonAdvisory?.id && session.messages.contains { $0.author == .you }),
                                   found: found,
                                   retry: { model.retry(session) },
                                   reply: { session.replying = m.id; NotificationCenter.default.post(name: .focusComposer, object: nil) },
                                   jump: { id in jump(id, proxy) },
                                   edit: m.author == .you && m.linked != true && LongChat.betweenTasks(session) ? { editing.value = m } : nil,
                                   branch: model.canBranch(m, in: session) ? { model.branch(m, in: session) } : nil,
                                   bookmarked: session.bookmarks.contains(m.id),
                                   bookmark: { toggleBookmark(m.id) })
                            .equatable()
                    }
                }
                if m.author != .you && session.bookmarks.contains(m.id) {
                    Button { toggleBookmark(m.id) } label: { Image(systemName: "bookmark.fill") }
                        .buttonStyle(.plain).font(Fonts.small).foregroundStyle(Palette.accent).accessibilityLabel("Remove bookmark")
                }
            }
            .contentShape(Rectangle()).contextMenu { if !m.isUsageNotice { menu(m) } }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GeometryReader { g in
            Color.clear.preference(key: MessageFrames.self, value: [m.id: g.frame(in: .named(session.id))])
                .onChange(of: tailJump.value == m.id, initial: true) { _, targeted in
                    guard targeted else { return }
                    tailJump.value = nil
                    if !session.isWorking, session.sideRuns.isEmpty, session.queued.isEmpty,
                       session.approvals.isEmpty, session.questions.isEmpty, session.plans.isEmpty,
                       g.size.height + Self.rowSpacing + Self.endSpace <= room {
                        following.value = true
                        proxy.scrollTo("end", anchor: .bottom)
                        markRead()
                    }
                }
        })
        .id(m.id)
    }

    private func content(_ proxy: ScrollViewProxy) -> some View {
        let named = named
        let all = session.visibleMessages
        let results = matches
        let found = results.indices.contains(pick.value) ? results[pick.value] : nil
        return VStack(alignment: .leading, spacing: Self.rowSpacing) {
            // Keep history lazy, but always measure the streaming reply and
            // controls so their height isn't estimated while the reader scrolls.
            LazyVStack(alignment: .leading, spacing: 0) {
                if let source = session.chatState.continuedFrom, let rows = ContinuationBrief.read(session)?.recap, !rows.isEmpty {
                    ContinuationRecap(source: source, rows: rows).id("recap").padding(.bottom, Self.rowSpacing)
                }
                ForEach(Array(all.enumerated()), id: \.element.id) { index, m in
                    cell(m, named: named, date: index > 0 && !Calendar.current.isDate(m.date, inSameDayAs: all[index - 1].date),
                         found: m.id == found, proxy: proxy)
                        // A prompt already reserves this space for its hover actions.
                        .padding(.bottom, index < all.count - 1 && (m.author != .you || m.checkIn != nil) ? Self.rowSpacing : 0)
                }
            }
            ForEach(session.sideRuns) { r in SideRunCard(session: session, run: r) }
            if session.isWorking, !session.isCollab || LiveReply.started(session) {
                LiveReply(session: session, named: named)
            }
            ForEach(session.approvals) { a in ApprovalCard(session: session, approval: a).id(a.id) }
            ForEach(session.questions) { q in QuestionCard(session: session, question: q).id(q.id) }
            ForEach(session.plans) { p in PlanCard(session: session, plan: p).id(p.id) }
            QueuedList(session: session)
            // Include the breathing room in the target so its edge is the
            // actual bottom, including after a live row becomes a saved reply.
            Color.clear.frame(height: Self.endSpace).id("end")
        }
        .animation(reduceMotion ? nil : Motion.settle, value: shape)
        .frame(maxWidth: 680)
        .padding(.horizontal, 28).padding(.top, 8)
        .frame(maxWidth: .infinity)
        .frame(minHeight: room, alignment: .top)
        .background(TranscriptScroll(following: following, topInset: pinned.value, read: markRead))
        .background(GeometryReader { g in
            Color.clear.onChange(of: g.size.height > room + 1, initial: true) { _, large in overflows.value = large }
        })
    }

    @ViewBuilder private func bottom(_ proxy: ScrollViewProxy) -> some View {
        if !following.value || back.value != nil {
            let unread = session.chatState.firstUnread
            let count = session.messages.firstIndex { $0.id == unread }.map {
                session.messages[$0...].filter { $0.author == .claude }.count
            } ?? 0
            ReadingControls(count: count, resume: back.value.map { id in
                { back.value = nil; jump(id, proxy, remember: false) }
            }, firstUnread: unread.map { id in { jump(id, proxy) } }, end: { toEnd(proxy) })
        }
    }

    private func timeline(_ proxy: ScrollViewProxy) -> some View {
        ScrollView { content(proxy) }
            .coordinateSpace(name: session.id)
            .onPreferenceChange(MessageFrames.self) { frames in
                let first = frames.filter { $0.value.maxY > pinned.value + 2 && $0.value.minY < viewport.value }
                    .min { $0.value.minY < $1.value.minY }?.key
                if let first, first != top.value { top.value = first }
            }
            .background(GeometryReader { g in Color.clear
                .onChange(of: g.size.height, initial: true) { _, h in viewport.value = h } })
            .scrollIndicators(.hidden)
            .focusable()
            .focusEffectDisabled(!showKeyboardFocus)
            .onKeyPress(keys: [.upArrow, .downArrow]) { handle($0, proxy) }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    Header(session: session)
                    if finding.value { findBar(proxy).frame(maxWidth: .infinity, alignment: .trailing) }
                    CheckInBar(session: session)
                    PlanPin(session: session).id(session.plan?.proposedIn)
                }
                .background(GeometryReader { g in Color.clear
                    .onChange(of: g.size.height, initial: true) { _, h in pinned.value = h } })
                .background {
                    // Keep the controls clear as older messages scroll beneath them.
                    VStack(spacing: 0) {
                        Palette.bg
                        LinearGradient(stops: [
                            .init(color: Palette.bg, location: 0),
                            .init(color: Palette.bg.opacity(0.85), location: 0.5),
                            .init(color: Palette.bg.opacity(0), location: 1)
                        ], startPoint: .top, endPoint: .bottom).frame(height: 15)
                    }.padding(.bottom, -8).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) { bottom(proxy) }
            .overlay(alignment: .trailing) {
                if overflows.value, !prompts.isEmpty, room > 130 {
                    PromptRail(prompts: prompts, current: top.value, jump: { jump($0, proxy) }) {
                        if let first = session.visibleMessages.first { jump(first.id, proxy) }
                    }.padding(.top, pinned.value)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .scrollChatToEnd)) { _ in toEnd(proxy) }
            .onReceive(NotificationCenter.default.publisher(for: .jumpToRequest)) { n in
                if let id = n.object as? String { request(id, proxy) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .findInConversation)) { _ in openFind() }
            .onReceive(NotificationCenter.default.publisher(for: .returnToReading)) { _ in
                if finding.value { finding.value = false; query.value = ""; revealedStep.value = nil }
                else if let id = back.value { back.value = nil; jump(id, proxy, remember: false) }
            }
            .onChange(of: finding.value || back.value != nil) { _, active in canGoBack = active }
            .background(Button("") { openFind() }.keyboardShortcut("f").opacity(0).allowsHitTesting(false))
    }

    private func openFind() {
        finding.value = true
        DispatchQueue.main.async { findFocused = true }
    }

    var body: some View {
        ScrollViewReader { proxy in
            timeline(proxy)
                .sheet(item: $editing.value) { EditChatPrompt(session: session, message: $0) }
                .onAppear { DispatchQueue.main.async { restore(proxy) } }
                .onDisappear { savePlace(); canGoBack = false }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in savePlace() }
                .onChange(of: session.jumpTarget) {
                    if let id = session.jumpTarget { session.jumpTarget = nil; jump(id, proxy) }
                }
                .onChange(of: session.requestTarget) {
                    if let id = session.requestTarget { session.requestTarget = nil; request(id, proxy) }
                }
                .onChange(of: session.messages.count) { old, _ in changed(old) }
        }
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
            PassLine(session: session, message: m, pass: p)
        } else if let r = m.report {
            ReportCard(session: session, message: m, report: r)
        } else if let id = m.step, !expanded.value && m.id != revealedStep.value {
            FoldedStep(message: m, step: session.plan?.steps.first { $0.id == id },
                       initiallyOpen: m.date >= readingSince.value && !m.text.isEmpty, full: row)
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

/// One-on-one: the model's name and version sit quietly under its reply.
/// The time sits quietly under every message; Copy and Retry show on hover.
struct MessageRow: View, Equatable {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let folder: URL
    var named = false         // say who it is above each reply
    let isLast: Bool
    let canRetry: Bool
    var found = false                  // the message Find in chat is on
    let retry: () -> Void
    var reply: () -> Void = {}
    var jump: (UUID) -> Void = { _ in }
    var edit: (() -> Void)? = nil      // only when the model can go back to before this message
    var branch: (() -> Void)? = nil
    let bookmarked: Bool
    let bookmark: () -> Void
    @StateObject private var hover = Box(false)
    @StateObject private var copied = Box(false)
    @AppStorage("chatTextScale") private var chatTextScale = 1.0
    @StateObject private var expanded = Box(false)

    static func == (a: MessageRow, b: MessageRow) -> Bool {
        a.message == b.message && a.folder == b.folder && a.named == b.named && a.isLast == b.isLast && a.canRetry == b.canRetry && a.found == b.found && (a.edit == nil) == (b.edit == nil) && (a.branch == nil) == (b.branch == nil) && a.bookmarked == b.bookmarked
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
                                let rest = Mention.versioned(rest)
                                Text(rest).font(Fonts.reading).foregroundStyle(Palette.reading).lineHeight(14, 22)
                                    .textSelection(.enabled)
                                    .overlay(alignment: .topLeading) {
                                        if chatTextScale == 1 {
                                            TagOverlay(text: rest, spacing: 22 - 14 * 1.2, ground: Palette.surface2)
                                        }
                                    }
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .padding(.bottom, 24)
            .overlay(alignment: .bottomTrailing) { mine }
            .contentShape(Rectangle())
            .onHover { hover.value = $0 }
        case .claude:
            // When more than one model has spoken here, each reply says who it is.
            if named {
                Spoken(provider: message.provider, name: message.agent, role: message.role ?? "", date: message.date) { said }
                    .overlay(alignment: .topTrailing) {
                        if hover.value, message.part != true { actions.padding(.leading, 8).background(Palette.bg) }
                    }
                    .contentShape(Rectangle()).onHover { hover.value = $0 }
            } else { said.contentShape(Rectangle()).onHover { hover.value = $0 } }
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message.text, forType: .string)
        copied.value = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied.value = false }
    }

    private var mine: some View {
        HStack(spacing: 0) {
            if message.heard == false {
                Text("Not read yet").font(Fonts.small).foregroundStyle(Palette.text3).padding(.trailing, 6)
            }
            if hover.value { time.padding(.trailing, 4) }
            if hover.value || bookmarked {
                Action(icon: bookmarked ? "bookmark.fill" : "bookmark",
                       label: bookmarked ? "Remove bookmark" : "Bookmark", action: bookmark)
            }
            if hover.value && !message.text.isEmpty {
                Action(icon: copied.value ? "checkmark" : "doc.on.doc", label: copied.value ? "Copied" : "Copy", action: copy)
                if let edit { Action(icon: "pencil", label: "Edit", action: edit) }
            }
        }
        .frame(height: 24)
    }

    /// What you can do with a reply, while the mouse is on it.
    private var actions: some View {
        HStack(spacing: 0) {
            if !bookmarked { Action(icon: "bookmark", label: "Bookmark", action: bookmark) }
            Action(icon: copied.value ? "checkmark" : "doc.on.doc", label: copied.value ? "Copied" : "Copy", action: copy)
            Action(icon: "arrowshape.turn.up.left", label: "Reply", action: reply)
            if let branch { Action(icon: "arrow.triangle.branch", label: "Branch", action: branch) }
            if isLast, canRetry, message.linked != true { Action(icon: "arrow.counterclockwise", label: "Retry", action: retry) }
        }
    }

    private var said: some View {
            VStack(alignment: .leading, spacing: 8) {
                let steps = message.steps ?? []
                let results = VideoResults(message.text, folder: folder)
                if !results.text.isEmpty { ReplyBody(text: Mention.versioned(results.text), steps: [], live: false).id(chatTextScale) }
                ForEach(results.urls, id: \.self) { VideoPreview(url: $0) }
                if !steps.isEmpty || message.handoff != nil || message.tokens != nil || message.thoughtSeconds != nil {
                    HStack(spacing: 5) {
                        Button { expanded.value.toggle() } label: {
                            HStack(spacing: 5) {
                                Image(systemName: expanded.value ? "chevron.down" : "chevron.right").font(.system(size: 9))
                                EditCards.activity(steps).monospacedDigit().lineLimit(1)
                            }
                        }.buttonStyle(.plain).accessibilityLabel(expanded.value ? "Hide reply details" : "Show reply details")
                        if expanded.value, let use = message.tokens { TokenMeta(use: use) }
                    }.font(Fonts.small).foregroundStyle(Palette.text3)
                    if expanded.value {
                        if let h = message.handoff { HandoffLine(handoff: h, agent: message.agent) }
                        ReplyBody(text: "", steps: steps, thoughtSeconds: message.thoughtSeconds, thinking: message.thinking)
                    }
                }
                if let mems = message.memories, !mems.isEmpty { SavedMemoryCard(texts: mems) }
                if expanded.value, steps.contains(where: { $0.kind == .edit && !$0.failed }) { EditCards(steps: steps) }
                let pages = steps.filter { $0.kind == .web }.flatMap { $0.urls ?? [] }
                if expanded.value, !pages.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Sources").font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                        Sources(urls: Array(NSOrderedSet(array: pages).array as? [String] ?? pages))
                    }
                }
                if message.stopped {
                    Text("Stopped").font(Fonts.small).foregroundStyle(Palette.text2)
                }
                if message.limit != nil {
                    LimitCard(message: message, latest: isLast && message.linked != true, retry: retry)
                } else if message.error != nil {
                    TroubleCard(message: message, latest: isLast && message.linked != true, retry: retry)
                    Button { model.reportProblem() } label: {
                        Label("Report issue", systemImage: "exclamationmark.bubble")
                    }
                    .buttonStyle(.plain).font(Fonts.small).foregroundStyle(Palette.text2).hand()
                    .help("Review what to share before sending feedback")
                }
                // Cut off by your message: the rest, with its buttons, is in the next part.
                if message.part != true {
                    SeeIt(text: message.text, steps: steps, folder: folder, latest: isLast, shown: Set(results.urls.map(\.path)))
                    if !named {
                        HStack(spacing: 6) {
                            Avatar(provider: message.provider, size: 16)
                            Text(message.agent).font(Fonts.small).foregroundStyle(Palette.text2)
                            time
                            if hover.value { actions }
                        }.frame(height: 20)
                    }
                }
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
                Image(systemName: icon).font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.text2)
                .frame(width: 24, height: 24)
                .background(hover.value ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(label).accessibilityLabel(label)
            .onHover { hover.value = $0 }
        }
    }
}

/// The reply still coming in, then one quiet line: dots, "8s · 396 tokens · Thinking".
private struct LiveReply: View {
    @Environment(AppModel.self) private var model
    let session: Session
    var named = false

    @StateObject private var details = Box(false)
    static func started(_ s: Session) -> Bool {
        guard s.liveSteps.isEmpty && s.liveThinking.isEmpty else { return true }
        guard !s.live.isEmpty else { return false }
        // A teammate's bare PASS is a coordination signal, not a reply.
        return !s.isCollab || s.plan?.phase == .running || s.live.utf8.count > 32 ||
            !AppModel.isPassText(s.live)
    }

    var body: some View {
        if named {
            Spoken(provider: session.provider, name: session.who, role: session.current.map { $0.once ? "Asked once" : $0.role.name } ?? "") { reply }
        } else { reply }
    }

    private var reply: some View {
        VStack(alignment: .leading, spacing: 8) {
            ReplyBody(text: Mention.versioned(session.isCollab ? TeamPlan.hide(SharedMemory.hide(session.live), inStep: session.plan?.phase == .running) : SharedMemory.hide(session.live)), steps: details.value ? session.liveSteps : [],
                      thoughtSeconds: details.value && session.thoughtSeconds > 0 ? session.thoughtSeconds : nil,
                      thinking: session.liveThinking.isEmpty ? nil : session.liveThinking, live: true, stop: { NotificationCenter.default.post(name: .stopCurrentReply, object: session.id) })
            if !session.liveSteps.isEmpty || session.thoughtSeconds > 0 {
                Button { details.value.toggle() } label: {
                    let finished = session.liveSteps.filter(\.done)
                    if details.value || finished.isEmpty {
                        Text(details.value ? "Hide activity" : "Show activity")
                    } else {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.right").font(.system(size: 9))
                            EditCards.activity(finished).monospacedDigit().lineLimit(1)
                        }
                    }
                }.buttonStyle(.plain).font(Fonts.small).foregroundStyle(Palette.text3)
            }
            // One status line: here for one model, in the message bar for a team (with Stop and who's next).
            if !session.isCollab, case let .working(since, activity) = session.state {
                ActivityLine(since: since, tokens: session.liveTokens, activity: activity, tint: session.provider.tint)
            }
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
    @StateObject private var details = Box(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Avatar(provider: session.provider, size: 16).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                    ModelName(name: session.who, provider: session.provider)
                    Text("wants to \(approval.plain)").font(Fonts.panel).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
                }
                if let why = approval.why, !why.isEmpty {
                    Text(why).font(Fonts.panel).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !approval.summary.isEmpty {
                // What it would run, in view; a long one opens on click.
                Text(approval.summary).font(Fonts.mono).foregroundStyle(Palette.text2).textSelection(.enabled)
                    .lineLimit(details.value ? nil : 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(Palette.bg, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.border))
                if approval.tool == "grokbot_send" || approval.tool.hasSuffix("ask_session") ||
                    approval.summary.count > 240 || approval.summary.filter({ $0 == "\n" }).count > 2 {
                    Button(details.value ? "Show less" : "Show all of it") { details.value.toggle() }
                        .buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.accent)
                }
            }
            ApprovalControls(session: session, approval: approval)
            TextField("Or type what it should do instead, and press Return", text: $instead.value)
                .textFieldStyle(.plain).font(Fonts.small).foregroundStyle(Palette.text)
                .onSubmit {
                    let note = instead.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !note.isEmpty else { return }
                    model.answer(approval, in: session, allow: false, note: note)
                }
        }
        .padding(12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.borderStrong))
    }
}

struct ActivityLine: View {
    let since: Date
    let tokens: Int
    let activity: String
    var who: String? = nil
    var tint: Color = Palette.accent

    var body: some View {
        // A ring in the model's colour, what it's doing, then time and tokens.
        HStack(spacing: 8) {
            Spinner(tint: tint)
            if let who { Text(who).font(Fonts.smallStrong).foregroundStyle(Palette.text).lineLimit(1) }
            Text(activity).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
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
    @Environment(\.pictureGroup) private var group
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
        .onTapGesture { PictureViewer.show(url, alongside: group) }
        .help(url.lastPathComponent)
    }
}

enum ComposerInput {
    /// An ignored Return can end field editing. Insert at the actual selection
    /// so the text system retains caret position, undo and input method state.
    @MainActor static func insertLineBreak(_ event: NSEvent, in editor: (any NSTextInputClient)?) -> Bool {
        guard event.type == .keyDown,
              event.keyCode == 36 || event.keyCode == 76, // Return or keypad Enter
              event.modifierFlags.intersection([.shift, .command, .option, .control]) == .shift,
              let editor, !editor.hasMarkedText() else { return false }
        editor.insertText("\n", replacementRange: editor.selectedRange())
        return true
    }
}

private struct Composer: View {
    @AppStorage("chatTextScale") private var scale = 1.0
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
    @StateObject private var keyWatch = Box<Any?>(nil)
    @StateObject private var dropping = Box(false)
    @StateObject private var writing = Box(false)
    @StateObject private var compact = Box(false)
    @StateObject private var removedFile = Box<URL?>(nil)
    @StateObject private var pendingSave = Box<Task<Void, Never>?>(nil)

    private func rememberDraft(flush: Bool = false) {
        pendingSave.value?.cancel()
        session.draftText = text.value
        session.chatState.mention = mention.value
        session.chatState.inline = inline.value.isEmpty ? nil : inline.value
        if flush { model.save(session); return }
        pendingSave.value = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            model.save(session)
        }
    }

    private func remove(_ url: URL) {
        session.attachments.removeAll { $0 == url }
        removedFile.value = url
        model.save(session)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(mention.value.map { "Ask " + $0.displayName } ?? session.title)
                    .font(.headline).lineLimit(1)
                Spacer()
                Button("Collapse") { writing.value = false }.buttonStyle(QuietActionStyle()).keyboardShortcut(.cancelAction)
            }
            TextEditor(text: $text.value).font(Fonts.reading).scrollContentBackground(.hidden)
                .padding(12).background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
            if !session.attachments.isEmpty {
                Text(session.attachments.map(\.lastPathComponent).joined(separator: " · "))
                    .font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(2)
            }
            HStack {
                Button("Attach files") { attach() }.buttonStyle(QuietActionStyle())
                Spacer()
                Text("\(text.value.count) characters").font(Fonts.small).foregroundStyle(Palette.text2).monospacedDigit()
                PrimaryButton(label: session.isWorking ? sendHint : "Send") { writing.value = false; submit() }
                    .keyboardShortcut(.return, modifiers: .command).disabled(empty && session.attachments.isEmpty)
            }
        }.padding(22).frame(width: 560, height: 460).foregroundStyle(Palette.text).background(Palette.bg)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !slashItems.isEmpty {
                SlashMenu(items: slashItems, selected: min(slashPick.value, slashItems.count - 1)) { pickSlash($0) }
            }
            if !mentionItems.isEmpty {
                MentionMenu(items: mentionItems, selected: min(mentionPick.value, mentionItems.count - 1)) { pickMention($0, stay: $1) }
            }
            VStack(spacing: 0) {
            if let file = removedFile.value {
                HStack(spacing: 10) {
                    Text("Removed " + file.lastPathComponent).lineLimit(1)
                    Spacer()
                    Button("Undo") {
                        if !session.attachments.contains(file) { session.attachments.append(file) }
                        removedFile.value = nil
                        model.save(session)
                    }.foregroundStyle(Palette.accent)
                    Button { removedFile.value = nil } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Dismiss")
                }
                .font(Fonts.small).foregroundStyle(Palette.text2).buttonStyle(.plain).padding(.horizontal, 14).padding(.top, 10)
            }
            TeamStatus(session: session)
            VStack(alignment: .leading, spacing: 8) {
                // Pictures show as themselves, a tile above the text, as in ChatGPT and Claude.
                let pictures = session.attachments.filter { Self.isImage($0) }
                if !pictures.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(pictures, id: \.self) { url in
                                PictureTile(url: url) { remove(url) }
                            }
                        }
                        .environment(\.pictureGroup, pictures)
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
                                Button { remove(url) } label: {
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
                    let effort = m.effort.flatMap { level in ModelChoice.efforts(for: m.model).first { $0.0 == level }?.1 }
                    let label = [m.displayName, effort, m.stay ? "joins" : m.member == nil ? "once" : nil].compactMap { $0 }.joined(separator: " · ")
                    ModelTag(name: m.everyone ? m.name : label) { mention.value = nil }
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                        .help(label)
                }
                TextField(mention.value.map { "Ask \($0.displayName)…" } ?? placeholder, text: $text.value, axis: .vertical)
                    .textFieldStyle(.plain).font(Fonts.reading).foregroundStyle(Palette.text)
                    .lineLimit(1...10)
                    .overlay(alignment: .topLeading) { if scale == 1 { TagOverlay(text: text.value, typing: true) } }
                    .focused($focused)
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) || press.modifiers.contains(.option) { return .ignored }
                        if !mentionItems.isEmpty {
                            pickMention(mentionItems[min(mentionPick.value, mentionItems.count - 1)], stay: press.modifiers.contains(.control)); return .handled
                        }
                        if press.modifiers.contains(.control) { return .ignored }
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
                        rememberDraft()
                        // Starting to type starts the tool, so it's ready by the time you send.
                        if old.isEmpty && !new.isEmpty { model.prewarm(session) }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .focusComposer)) { _ in focused = true }
                    .onReceive(NotificationCenter.default.publisher(for: .inviteOnce)) { n in
                        guard n.object as? UUID == session.id, let picked = n.userInfo?["mention"] as? Mention else { return }
                        mention.value = picked
                        session.target = nil
                        focused = true
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .fillComposer)) { n in
                        if let t = n.object as? String { text.value += (text.value.isEmpty ? "" : "\n") + t; focused = true }
                    }
                }
                .frame(minHeight: 22, alignment: .leading)
                .padding(.leading, 6).padding(.trailing, 6).padding(.vertical, 4)
                controls
            }
            .padding(.horizontal, 9).padding(.top, 9).padding(.bottom, 9)
            }
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(dictation.listening || dropping.value ? Palette.accent : Palette.borderStrong))
            // Drop files or pictures on the message bar to attach them.
            .onDrop(of: [.fileURL, .image], isTargeted: $dropping.value) { providers in take(providers); return true }
            if let e = dictation.error { Text(e).font(Fonts.small).foregroundStyle(Palette.red) }
        }
        .frame(maxWidth: 680)
        .padding(.horizontal, 24).padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .background(GeometryReader { geo in
            Color.clear.onChange(of: geo.size.width < 540, initial: true) { _, small in compact.value = small }
        })
        .sheet(isPresented: $writing.value, onDismiss: { focused = true }) { editor }
        .onChange(of: mention.value) { rememberDraft() }
        .onChange(of: inline.value) { rememberDraft() }
        .onChange(of: session.replying) { rememberDraft() }
        .onChange(of: session.target) { rememberDraft() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in rememberDraft(flush: true) }
        .onReceive(NotificationCenter.default.publisher(for: .chooseChatModel)) { _ in
            open.value = session.isCollab ? "target" : "model"
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in rememberDraft(flush: true) }
        .onAppear {
            text.value = session.draftText
            mention.value = session.chatState.mention
            inline.value = session.chatState.inline ?? []
            focused = true
            keyWatch.value = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                guard focused, !writing.value, !PictureViewer.shared.isOpen, !model.modalPresented,
                      Workspace.shared.sheet == nil, let window = e.window, window === NSApp.keyWindow,
                      window.attachedSheet == nil else { return e }
                if ComposerInput.insertLineBreak(e, in: window.firstResponder as? any NSTextInputClient) { return nil }
                guard e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                      e.charactersIgnoringModifiers == "v", pasteAttachments() else { return e }
                return nil
            }
        }
        .onChange(of: model.modalPresented || writing.value || Workspace.shared.sheet != nil) { _, covered in
            if covered { dictation.stop() }
        }
        .onDisappear { dictation.stop(); rememberDraft(flush: true); if let m = keyWatch.value { NSEvent.removeMonitor(m) }; keyWatch.value = nil }
        .background {
            // Keyboard shortcuts from Claude: ⌘⇧M permissions, ⌘⇧I model, ⌘U attach.
            Group {
                Button("") { open.value = "access" }.keyboardShortcut("m", modifiers: [.command, .shift])
                Button("") { open.value = session.isCollab ? "target" : "model" }.keyboardShortcut("i", modifiers: [.command, .shift])
                Button("") { writing.value = true }.keyboardShortcut("e", modifiers: [.command, .shift])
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
                    if !compact.value { Text("On this Mac").font(Fonts.small).foregroundStyle(Palette.text2) }
                }
                .padding(.horizontal, 8).frame(height: 32)
                .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
                Spacer(minLength: 8)
                SecondaryButton(label: "Done talking", icon: "checkmark") { dictation.stop(); focused = true }
            } else {
                BarButton(icon: "plus", help: "Attach files, plan first, commands") { open.value = "add" }
                    .popover(isPresented: menu("add"), arrowEdge: .top) { addMenu }
                    .background(Color.clear.popover(isPresented: menu("tools"), arrowEdge: .top) { ToolsMenu(session: session) })
                let accessName = session.isCollab ? (CollabAccessMenu.summary(session.synced.filter { !$0.once })?.name ?? "Mixed access") : session.access.name
                BarButton(icon: "shield", label: compact.value ? nil : accessName, chevron: !compact.value,
                          help: "Permissions · \(accessName) (⌘⇧M)") { open.value = "access" }
                    .popover(isPresented: menu("access"), arrowEdge: .top) { accessMenu }
                Spacer(minLength: 8)
                if session.isCollab {
                    BarButton(label: targetName, detail: compact.value ? nil : targetEffort, provider: targetMember?.provider, chevron: true, help: "Who your message goes to") { open.value = "target" }
                        .popover(isPresented: menu("target"), arrowEdge: .top) { TargetMenu(session: session) { open.value = nil } }
                } else {
                    BarButton(label: session.who, detail: compact.value ? nil : effortName, provider: session.provider, chevron: true, help: "\(session.who) · \(effortName) (⌘⇧I)") { open.value = "model" }
                        .popover(isPresented: menu("model"), arrowEdge: .top) { ModelPicker(session: session) }
                }
                if !empty {
                    BarButton(icon: "arrow.up.left.and.arrow.down.right", help: "Expand draft (⇧⌘E)") { writing.value = true }
                }
                BarButton(icon: "mic", help: "Dictate") {
                    let text = text   // the box itself, so late words land in the right chat
                    dictation.start(read: { text.value }, write: { text.value = $0 })
                }
            }
            sendButton
        }
    }

    @ViewBuilder private var sendButton: some View {
        // Stop stays put while you type: sending adds to what it's doing, stopping ends it.
        // In a team the row above says who's working and holds Stop.
        if session.isWorking && !TeamStatus.hasStop(session) {
            Button { NotificationCenter.default.post(name: .stopCurrentReply, object: session.id) } label: {
                Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.onColor)
                    .frame(width: 28, height: 28).background(Palette.accentFill, in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain).help("Stop (Esc)")
            .disabled(PictureViewer.shared.isOpen)   // Esc closes the picture, not the reply
        }
        if !session.isWorking || !empty || !session.attachments.isEmpty || dictation.listening {
            Button(action: submit) {
                Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.onColor)
                    .frame(width: 28, height: 28).background(Palette.accentFill, in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(SendStyle())
            .disabled(empty && session.attachments.isEmpty)
            .accessibilityLabel(session.isWorking ? sendHint : "Send")
            .help(session.isWorking ? sendHint : "Send")
        }
    }

    private struct SendStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.8 : 1)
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
                MenuItem(icon: "powerplug", title: "Connections") { close(); model.openPanel(.overview) }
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
        return MenuList(width: 320) {
            Text("What \(session.who) can do without asking").font(Fonts.small).foregroundStyle(Palette.text2)
                .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 8)
            ForEach([Access.ask, .acceptEdits, .plan, .auto], id: \.self) { a in
                MenuItem(title: a.name, subtitle: a.hint, checked: session.access == a) { close(); model.setAccess(session, a) }
            }
            MenuDivider()
            MenuItem(title: Access.full.name, subtitle: Access.full.hint,
                     checked: session.access == .full) { close(); model.setAccess(session, .full) }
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
              let r = text.value.range(of: #"(^|\s)@[A-Za-z]*\z"#, options: .regularExpression) else { return nil }
        return String(text.value[r]).trimmingCharacters(in: .whitespaces).dropFirst().description
    }
    private var mentionItems: [Mention] {
        guard let q = mentionQuery else { return [] }
        return Mention.matches(Mention.options(for: session) { p in
            guard Accounts.shared.byProvider[p]?.signedIn == true else { return nil }
            return PlanLimit.full(model.usage(for: p)).map { "used up until \(PlanLimit.when($0.until))" }
                ?? UsagePanel.tightest(model.usage(for: p)).map { "\($0.0)% left" }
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
        m.author == .you ? "yourself" : m.agent
    }

    private var placeholder: String {
        if let id = session.replying, let quoted = session.messages.first(where: { $0.id == id }) {
            return quoted.author == .you ? "Add to your message…" : "Reply to \(Self.who(quoted, in: session))…"
        }
        if session.isCollab {
            let to = session.target.flatMap { t in session.members.first { $0.id == t } } ?? session.members.first { $0.role == .lead }
            let name = to.map { MemberChips.label($0, in: session) } ?? "the Lead"
            if session.target == nil { return session.isWorking ? "Add something while \(session.who) works…" : "Message the team…" }
            return "Message \(name)…"
        }
        if session.messages.isEmpty { return "Message \(session.who)…" }
        guard session.isWorking else { return "Reply to \(session.who)…" }
        return session.provider == .grok ? "Queue a message for when \(session.who) finishes…" : "Add something while \(session.who) works…"
    }
    private var sendHint: String { session.engine?.canSteer == true ? "Send now: \(session.who) reads it while it works" : "Sends when \(session.who) finishes" }
    private var targetMember: Member? {
        let members = session.synced.filter { !$0.once }
        if let id = session.target { return members.first { $0.id == id } }
        return members.first { $0.role == .lead } ?? members.first { $0.role == .builder }
    }
    private var targetName: String {
        guard let member = targetMember else { return "To the team" }
        let name = MemberChips.label(member, in: session)
        return session.target == nil ? name : "To \(name)"
    }
    private var targetEffort: String? {
        guard let member = targetMember, session.target == nil else { return nil }
        return ModelChoice.efforts(for: member.model).first { $0.0 == member.effort }?.1
    }
    private var effortName: String { ModelChoice.efforts(for: session.model).first { $0.0 == session.effort }?.1 ?? session.effort }
    private var empty: Bool { text.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func submit() {
        // The last words settle first, then it goes.
        if dictation.listening { dictation.stop { submit() }; return }
        dictation.drop()
        let t = text.value
        guard !empty || !session.attachments.isEmpty else { return }
        pendingSave.value?.cancel()
        removedFile.value = nil
        session.draftText = ""
        session.chatState.mention = nil
        session.chatState.inline = nil
        text.value = ""
        NotificationCenter.default.post(name: .scrollChatToEnd, object: nil)
        // Picked models that aren't here yet come in with the message, if their tag is still in it.
        let tagged = TagOverlay.tags(in: t).map(\.name)
        let picks = inline.value.filter { $0.model != mention.value?.model && tagged.contains($0.name) }
        let selected = mention.value
        inline.value = []
        mention.value = nil
        for event in UsageEvent.submission(in: session) { Telemetry.record(event) }
        model.send(t, in: session, recipient: selected, additional: picks, fromComposer: true)
    }
}

extension Notification.Name {
    static let stopCurrentReply = Notification.Name("stopCurrentReply")
    static let inviteOnce = Notification.Name("inviteOnce")
    static let jumpToRequest = Notification.Name("jumpToRequest")
    static let findInConversation = Notification.Name("findInConversation")
    static let returnToReading = Notification.Name("returnToReading")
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
    var provider: Provider?
    var chevron = false
    let help: String
    let action: () -> Void
    @StateObject private var hover = Box(false)

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let provider { Avatar(provider: provider, size: 16) }
                if let icon { Image(systemName: icon).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.text2) }
                if let label { Text(detail.map { "\(label) · \($0)" } ?? label).font(Fonts.small).lineLimit(1).foregroundStyle(Palette.text2) }
                if chevron { Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.text2) }
            }
            .padding(.horizontal, label == nil ? 0 : 8).frame(minWidth: 28, minHeight: 28)
            .background(hover.value ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.value = $0 }
        .help(help).accessibilityLabel(help)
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
                            Text(ModelChoice.short(m.id)).font(Fonts.smallStrong).foregroundStyle(Palette.text)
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
                    ModelPreferences.followLast = false
                    ModelPreferences.setPreferred(session.model, for: session.provider)
                    ModelPreferences.setEffort(session.effort, for: session.provider)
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
        guard Accounts.shared.byProvider[p]?.signedIn == true, let (left, window) = UsagePanel.tightest(model.usage(for: p)) else { return tool }
        return "\(left)% left · \(window) · \(tool)"
    }

    private func companyLine(_ p: Provider) -> String {
        guard Accounts.shared.byProvider[p]?.signedIn == true, let (left, _) = UsagePanel.tightest(model.usage(for: p)) else { return p.tool }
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
    @StateObject private var editing = Box<QueueEntry?>(nil)
    @StateObject private var removed = Box<QueueEntry?>(nil)
    @StateObject private var interrupt = Box<QueueEntry?>(nil)

    private var held: Bool { session.queued.contains { $0.held == true } }

    private func pause() {
        for i in session.queued.indices { session.queued[i].held = true }
        model.save(session)
    }

    private func resume() {
        guard !session.queued.isEmpty else { return }
        for i in session.queued.indices { session.queued[i].held = nil }
        model.save(session)
        if !session.isWorking && session.turns.isEmpty { model.sendNow(0, in: session) }
    }

    private func reorder(_ entry: QueueEntry, by offset: Int) {
        let other = entry.index + offset
        guard entry.current(in: session), session.queued.indices.contains(other) else { return }
        session.queued.swapAt(entry.index, other)
        model.save(session)
    }

    var body: some View {
        if !session.queued.isEmpty || removed.value != nil {
            VStack(spacing: 10) {
                if !session.queued.isEmpty {
                    HStack {
                        Label("\(session.queued.count) queued", systemImage: "tray")
                        Spacer()
                        if held { Button("Resume all", action: resume) }
                        if session.queued.contains(where: { $0.held != true }) {
                            Button("Pause all", action: pause)
                        }
                    }.buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                }
                ForEach(Array(session.queued.enumerated()), id: \.offset) { i, q in
                    row(QueueEntry(index: i, message: q))
                }
                if let entry = removed.value {
                    HStack {
                        Text("Removed from queue")
                        Spacer()
                        Button("Undo") {
                            var item = entry.message
                            item.held = true
                            session.queued.insert(item, at: min(entry.index, session.queued.count))
                            removed.value = nil
                            model.save(session)
                        }
                        Button { removed.value = nil } label: { Image(systemName: "xmark") }.accessibilityLabel("Dismiss")
                    }.font(Fonts.small).buttonStyle(.plain).foregroundStyle(Palette.text2)
                }
            }
            .padding(12).background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .sheet(item: $editing.value) { entry in QueueEditor(session: session, entry: entry) }
            .alert("Stop the current reply and send this message?", isPresented: Binding(
                get: { interrupt.value != nil }, set: { if !$0 { interrupt.value = nil } }
            ), presenting: interrupt.value) { entry in
                Button("Cancel", role: .cancel) {}
                Button("Stop and send", role: .destructive) {
                    if entry.current(in: session) { model.sendNow(entry.index, in: session) }
                }
            }
        }
    }

    private func row(_ entry: QueueEntry) -> some View {
        let q = entry.message
        let i = entry.index
        return VStack(alignment: .leading, spacing: 6) {
            if let files = q.files { Attached(files: files, queued: true) }
            if !q.text.isEmpty {
                Text(q.text).font(Fonts.body).foregroundStyle(Palette.text).lineLimit(3).textSelection(.enabled)
            }
            HStack(spacing: 10) {
                Text(ChatView.queuedLabel(i, q, in: session)).foregroundStyle(Palette.text3).lineLimit(1)
                Spacer(minLength: 4)
                Button { reorder(entry, by: -1) } label: { Image(systemName: "arrow.up") }
                    .disabled(i == 0).accessibilityLabel("Move up")
                Button { reorder(entry, by: 1) } label: { Image(systemName: "arrow.down") }
                    .disabled(i + 1 >= session.queued.count).accessibilityLabel("Move down")
                Button {
                    guard entry.current(in: session) else { return }
                    pause()
                    editing.value = QueueEntry(index: i, message: session.queued[i])
                } label: { Image(systemName: "pencil") }.help("Pause and edit").accessibilityLabel("Pause and edit")
                Button {
                    guard entry.current(in: session) else { return }
                    removed.value = entry
                    model.removeQueued(i, in: session)
                } label: { Image(systemName: "xmark") }.accessibilityLabel("Remove from queue")
                Button(session.isWorking ? "Send now" : "Send") {
                    guard entry.current(in: session) else { return }
                    if session.isWorking { interrupt.value = entry }
                    else { model.sendNow(i, in: session) }
                }.foregroundStyle(Palette.accent)
            }.buttonStyle(.plain).font(Fonts.small).foregroundStyle(Palette.text2)
        }.padding(10).background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct QueueEntry: Identifiable {
    var id = UUID()
    let index: Int
    let message: QueuedMessage
    func current(in s: Session) -> Bool {
        s.queued.indices.contains(index) && s.queued[index] == message
    }
}

private struct QueueEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: Session
    let entry: QueueEntry
    @StateObject private var clearPicks = Box(false)
    @StateObject private var text = Box("")
    @StateObject private var target = Box<UUID?>(nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit queued message").font(Fonts.title)
            Text("Queue paused. Resume when you’re ready.").font(Fonts.small).foregroundStyle(Palette.text2)
            TextEditor(text: $text.value).font(Fonts.body).scrollContentBackground(.hidden).padding(10)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
            if !clearPicks.value, entry.message.recipient != nil || entry.message.additional != nil {
                HStack {
                    let names = ([entry.message.recipient].compactMap { $0 } + (entry.message.additional ?? [])).map(\.displayName)
                    Text(names.joined(separator: ", ")).font(Fonts.small)
                    Button("Clear recipients") { clearPicks.value = true; target.value = nil }.buttonStyle(QuietActionStyle())
                }
            }
            if let files = entry.message.files { Attached(files: files, queued: true) }
            HStack {
                if (clearPicks.value || entry.message.recipient == nil) && (session.isCollab || entry.message.target != nil) {
                    let targets = session.synced.filter { !$0.once }.map { ($0.name, Optional($0.id)) }
                    ChoiceButton(label: "To", options: [("Default", UUID?.none)] + targets,
                                 selected: target.value, width: 182) { pick in
                        target.value = pick
                        clearPicks.value = true
                    }
                }
                Spacer()
                SecondaryButton(label: "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                PrimaryButton(label: "Save") {
                    guard entry.current(in: session) else { return }
                    var item = entry.message
                    item.text = text.value
                    if clearPicks.value { item.retarget(target.value) }
                    else {
                        let tags = TagOverlay.tags(in: text.value).map(\.name)
                        item.additional = item.additional?.filter { tags.contains($0.name) }
                    }
                    session.queued[entry.index] = item
                    model.save(session)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!entry.current(in: session) || (text.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && entry.message.urls.isEmpty))
            }
        }
        .onAppear {
            text.value = entry.message.text
            if let reply = entry.message.replying,
               let author = session.messages.first(where: { $0.id == reply })?.speaker,
               let member = session.synced.first(where: { $0.model == author && !$0.once }) {
                target.value = member.id
            } else {
                target.value = session.synced.first { $0.id == entry.message.target }?.id
                if entry.message.target != nil && target.value == nil { clearPicks.value = true }
            }
        }
        .padding(22).frame(width: 480, height: 340).foregroundStyle(Palette.text).background(Palette.bg)
    }
}

/// Files you attached: pictures and videos as previews, everything else as a named chip.
private struct Attached: View {
    let files: [String]
    var queued = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(files, id: \.self) { f in
                let url = URL(fileURLWithPath: f)
                if PictureViewer.shows(url) {
                    ImageBlock(path: f, maxWidth: 240)
                } else if VideoPreview.supports(url) {
                    VideoPreview(url: url).frame(maxWidth: 240)
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "doc").font(.system(size: 11)).foregroundStyle(Palette.text2)
                        Text((f as NSString).lastPathComponent).font(Fonts.small).foregroundStyle(Palette.text).lineLimit(1)
                    }
                    .padding(.horizontal, 12).frame(height: 28)
                    .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
                    .onTapGesture { PictureViewer.show(url) }
                }
            }
        }
        .environment(\.pictureGroup, queued ? files.map { URL(fileURLWithPath: $0) } : [])
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
