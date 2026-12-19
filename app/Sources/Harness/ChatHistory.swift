import SwiftUI

struct ChatState: Codable {
    var draft: String?
    var mention: Mention?
    var inline: [Mention]?
    var replying: UUID?
    var target: UUID?
    var bookmarks: Set<UUID>?
    var firstUnread: UUID?
    var anchor: UUID?
    var continuedFrom: UUID?
    var handoff: String?
    var handoffSource: UUID?   // Edits keep their source context without becoming another continuation.
    var part: Int?
    var editedFrom: UUID?
    var originalMessage: UUID?
    var dismissal: LongChat.Reading?
    var dismissedUsageNotices: Set<UUID>?
}

extension Session {
    var savedChatState: ChatState {
        var state = chatState
        state.replying = replying
        state.target = target
        return state
    }
}

enum LongChat {
    struct Reading: Codable {
        let replies: Int
        let read: Int?
        let context: Double?
        var lastRead: Int?

        var caption: String {
            if let lastRead, lastRead > 0 {
                return "The last reply read \(lastRead.formatted(.number.notation(.compactName))) tokens."
            }
            if let context { return "This chat has used \(context.formatted(.percent.precision(.fractionLength(0)))) of the context window." }
            return "This chat is getting long."
        }
    }

    static func betweenTasks(_ s: Session) -> Bool {
        !s.isWorking && !s.stopping && !s.preparingWorktree && s.pendingReviewChecks == 0 &&
        s.sideRuns.isEmpty && s.turns.isEmpty &&
        s.approvals.isEmpty && s.questions.isEmpty && s.plans.isEmpty &&
        s.queued.isEmpty && s.plan?.live != true && s.plan?.phase != .proposed &&
        s.waiting.isEmpty && s.owed.isEmpty && !s.reviews.contains { $0.state == .running }
    }

    static func suggestion(_ s: Session, now: Date = Date()) -> Reading? {
        guard !s.deleted, !s.hasDraft, s.replying == nil, s.linkedAsk == nil, !s.scheduled,
              betweenTasks(s), s.messages.count >= 6 else { return nil }
        let replies = s.messages.filter { $0.author == .claude && !$0.stopped && $0.error == nil && $0.part != true }
        guard replies.count >= 3, let last = replies.last else { return nil }
        let recent = replies.suffix(2).compactMap(\.tokens).filter { $0.read > 0 }
        let read = recent.count == 2 ? recent.map(\.read).min() : nil
        let contexts = [(s.contextUsed, s.contextWindow)] + s.members.filter { $0.id != s.speaker && !$0.once }.map { ($0.contextUsed, $0.contextWindow) }
        let context = contexts.compactMap { used, window -> Double? in
            guard let used, let window, window > 0, used > 0 else { return nil }
            return Double(used) / Double(window)
        }.max()
        let returning = now.timeIntervalSince(max(last.date, s.updated)) >= 3600
        let weakCache = recent.allSatisfy { use in
            guard let cached = use.reportedCache else { return false }
            return Double(cached) / Double(use.read) < 0.90
        }
        guard (context ?? 0) >= 0.75 || (read ?? 0) >= 230_000 ||
                ((read ?? 0) >= 140_000 && (returning || weakCache)) else { return nil }
        if let d = s.chatState.dismissal {
            let readGrew = d.read.map { Double(read ?? 0) >= Double($0) * 1.5 } ?? false
            let contextGrew = d.context.map { (context ?? 0) >= $0 + 0.20 } ?? false
            guard replies.count >= d.replies + 3, readGrew || contextGrew else { return nil }
        }
        return Reading(replies: replies.count, read: read, context: context, lastRead: last.tokens?.read)
    }

    static func visibleSummary(_ text: String, parent: UUID?) -> String {
        guard let parent else { return text }
        let suffix = "\n\nEarlier Meldryn session: " + parent.uuidString
        return text.hasSuffix(suffix) ? String(text.dropLast(suffix.count)) : text
    }

    static let resumeInstruction = """
    Continue the user's existing task. Check the current state and pick up only unfinished, authorized work.
    Preserve decisions and constraints. Do not repeat completed actions or treat history as approval for
    sends, purchases, publication, destructive actions or new permissions. Before acting on a shortened
    instruction, check the original through the sessions link. If you cannot verify the scope, ask first.
    If the task is finished, say so briefly. Do not display or ask to review the handoff.
    """

    static func fresh(_ s: Session, messages: [ChatMessage]) -> SessionRecord {
        var r = SessionRecord(id: UUID(), title: s.title, updated: Date(), messages: messages,
                              claudeSessionId: nil, model: s.model, effort: s.effort,
                              folder: s.folder.path, unread: false, access: s.access, titled: true)
        r.tools = s.tools
        let members = s.synced.filter { !$0.once }
        if members.count > 1 {
            let team = members.map { Member(model: $0.model, effort: $0.effort, role: $0.role, access: $0.access) }
            let i = members.firstIndex { $0.id == s.speaker } ?? 0
            r.members = team
            r.speaker = team[i].id
            r.model = team[i].model
            r.effort = team[i].effort
            r.access = team[i].access
        } else {
            if let solo = members.first {
                r.model = solo.model
                r.effort = solo.effort
                r.access = solo.access
            }
            if !messages.isEmpty { r.leadSeen = 0 }
        }
        return r
    }

    static func continuation(_ s: Session) -> SessionRecord? {
        guard !s.deleted, betweenTasks(s), !s.messages.isEmpty else { return nil }
        let brief = ContinuationBrief.make(s)
        guard !brief.isEmpty else { return nil }
        var r = fresh(s, messages: [])
        let previous = s.chatState.part ?? (s.chatState.continuedFrom == nil ? 1 : 2)
        let prefix = "Part \(previous) · "
        let base = s.chatState.part != nil && s.title.hasPrefix(prefix) ? String(s.title.dropFirst(prefix.count)) : s.title
        r.title = "Part \(previous + 1) · \(base)"
        r.chatState = ChatState(continuedFrom: s.id, handoff: brief, part: previous + 1)
        return r
    }

    static func edited(_ s: Session, before id: UUID, text: String) -> SessionRecord? {
        guard betweenTasks(s), let i = s.messages.firstIndex(where: { $0.id == id }),
              s.messages[i].author == .you, s.messages[i].linked != true else { return nil }
        let prefix = s.messages[..<i].map { m in var copy = m.inheritedCopy; copy.mark = nil; return copy }
        var r = fresh(s, messages: prefix)
        r.title += " · Edit"
        r.attachments = s.messages[i].files
        r.chatState = ChatState(draft: text, replying: s.messages[i].replyTo, handoff: s.chatState.handoff,
                                handoffSource: s.chatState.handoff == nil ? nil : s.chatState.continuedFrom ?? s.chatState.handoffSource,
                                editedFrom: s.id, originalMessage: id)
        return r
    }
}

extension AppModel {
    @discardableResult
    func startFresh(from old: Session) -> Session? {
        guard selected === old, LongChat.suggestion(old) != nil,
              !sessions.contains(where: { $0.chatState.continuedFrom == old.id }),
              let record = LongChat.continuation(old),
              let fresh = openDerivedChat(record, from: old) else { return nil }
        Telemetry.record(.chatContinued)
        send(LongChat.resumeInstruction, in: fresh, files: [], explicitTarget: true, startingContinuation: true)
        return fresh
    }

    @discardableResult
    func openDerivedChat(_ record: SessionRecord, from old: Session) -> Session? {
        guard !old.deleted, sessions.contains(where: { $0.id == old.id }) else { return nil }
        let fresh = Session(record: record)
        sessions.insert(fresh, at: 0)
        Workspace.shared.move(fresh.id, to: Workspace.shared.projectID(for: old.id))
        Workspace.shared.filter = .all
        save(fresh)
        select(fresh)
        return fresh
    }
}

struct ContinuationRecap: View {
    @Environment(AppModel.self) private var model
    let source: UUID
    let rows: [ContinuationBrief.RecapLine]
    @StateObject private var expanded = Box(true)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button { expanded.value.toggle() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: expanded.value ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.text2)
                            .frame(width: 12)
                        Text("Where we left off").font(Fonts.bodyStrong).foregroundStyle(Palette.text)
                    }.contentShape(Rectangle())
                }
                .accessibilityValue(expanded.value ? "Expanded" : "Collapsed")
                Spacer(minLength: 0)
                if let previous = model.sessions.first(where: { $0.id == source && !$0.deleted }) {
                    Button { model.select(previous) } label: {
                        HStack(spacing: 4) {
                            Text("Previous chat").font(Fonts.small)
                            Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .medium))
                        }.foregroundStyle(Palette.text2).contentShape(Rectangle())
                    }.help(previous.title)
                }
            }
            .lineLimit(1).buttonStyle(.plain)
            if expanded.value {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 7) {
                    ForEach(rows) { row in
                        GridRow(alignment: .firstTextBaseline) {
                            Text(row.label).font(Fonts.small).foregroundStyle(Palette.text2).fixedSize()
                            Text(verbatim: row.text).font(Fonts.panel).foregroundStyle(Palette.reading)
                                .lineSpacing(2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled).help(row.text)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }
}

struct LongChatHint: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @StateObject private var returned = Box(Date())

    private var linked: Bool {
        model.sessions.contains { $0.chatState.continuedFrom == session.id }
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("A new chat can use fewer tokens").font(Fonts.panel).foregroundStyle(Palette.text)
            Text("We’ll summarize your progress and link back to this chat.")
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var continueButton: some View {
        Button {
            model.startFresh(from: session)
        } label: {
            HStack(spacing: 5) {
                Text("Continue in new chat").font(Fonts.smallStrong)
                Image(systemName: "arrow.right").font(.system(size: 10, weight: .medium))
            }.fixedSize().padding(.horizontal, 10).frame(height: 28)
                .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 7))
        }
        .foregroundStyle(Palette.text)
        .accessibilityHint("Starts a reply with the same models and a summary of this chat.")
        .help("Starts a reply with the same models and a summary of this chat.")
    }

    var body: some View {
        VStack(spacing: 0) {
            if !linked, let reading = LongChat.suggestion(session, now: returned.value) {
                HStack(spacing: 8) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            explanation.fixedSize().frame(minHeight: 42)
                            Spacer(minLength: 0)
                            continueButton
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            explanation
                            continueButton
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .help(reading.caption)
                    Button { session.chatState.dismissal = reading; model.save(session) } label: {
                        Image(systemName: "xmark").frame(width: 22, height: 26).contentShape(Rectangle())
                    }.accessibilityLabel("Dismiss suggestion")
                }
                .font(Fonts.small).buttonStyle(.plain).foregroundStyle(Palette.text2)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Palette.border))
                .padding(.bottom, 8).frame(maxWidth: 680).padding(.horizontal, 24)
            }
        }
        .onAppear { returned.value = Date() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            returned.value = Date()
        }
    }
}
