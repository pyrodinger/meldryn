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
    var editedFrom: UUID?
    var originalMessage: UUID?
    var dismissal: LongChat.Reading?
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
    }

    static func betweenTasks(_ s: Session) -> Bool {
        !s.isWorking && !s.stopping && s.sideRuns.isEmpty && s.turns.isEmpty &&
        s.approvals.isEmpty && s.questions.isEmpty && s.plans.isEmpty &&
        s.queued.isEmpty && s.plan?.live != true && s.plan?.phase != .proposed &&
        s.waiting.isEmpty && s.owed.isEmpty && !s.reviews.contains { $0.state == .running }
    }

    static func suggestion(_ s: Session, now: Date = Date()) -> Reading? {
        guard betweenTasks(s), s.messages.count >= 6 else { return nil }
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
        return Reading(replies: replies.count, read: read, context: context)
    }

    static func summary(_ s: Session) -> String {
        let plan = s.plan
        let report = s.messages.reversed().compactMap(\.report).first
        let first = s.messages.first { $0.author == .you }?.text
        let latest = s.messages.last { $0.author == .claude && !$0.text.isEmpty }?.text
        func shorten(_ text: String, _ n: Int) -> String {
            text.count <= n ? text : String(text.prefix(n)) + "…"
        }
        func list(_ lines: [String]) -> String {
            var seen = Set<String>()
            return lines.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(6)
                .map { "• " + shorten($0, 200) }.joined(separator: "\n")
        }
        let steps = plan?.steps ?? []
        let decisions = (report?.decided.map(\.text) ?? []) + steps.flatMap { $0.decided ?? [] }
        let files = s.messages.reversed().flatMap { m -> [String] in
            (m.files ?? []) + (m.steps ?? []).filter { $0.kind == .edit }.compactMap(\.detail)
        }
        var done = (report?.done.map(\.text) ?? []) + steps.compactMap(\.done) + (s.summary?.done ?? [])
        if done.isEmpty, let latest { done = [latest] }
        let left = (report?.asks.map(\.text) ?? []) + steps.filter { $0.state != .done }.map(\.text)
        let goal = shorten(plan?.goal ?? first ?? s.title, 360)
        let overview = s.summary.map { "\n" + shorten($0.text, 360) } ?? ""
        return """
        Goal
        \(goal)\(overview)

        Decisions
        \(list(decisions))

        Files
        \(list(files))

        Done
        \(list(done))

        What’s left
        \(list(left))
        """
    }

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

    static func continuation(_ s: Session, summary: String) -> SessionRecord? {
        let text = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, betweenTasks(s) else { return nil }
        let message = ChatMessage(author: .you, text: text + "\n\nEarlier Meldryn session: " + s.id.uuidString)
        var r = fresh(s, messages: [message])
        r.title += " · Continued"
        r.chatState = ChatState(continuedFrom: s.id)
        return r
    }

    static func edited(_ s: Session, before id: UUID, text: String) -> SessionRecord? {
        guard betweenTasks(s), let i = s.messages.firstIndex(where: { $0.id == id }),
              s.messages[i].author == .you, s.messages[i].linked != true else { return nil }
        let prefix = s.messages[..<i].map { m in var copy = m; copy.mark = nil; return copy }
        var r = fresh(s, messages: prefix)
        r.title += " · Edit"
        r.attachments = s.messages[i].files
        r.chatState = ChatState(draft: text, replying: s.messages[i].replyTo, editedFrom: s.id, originalMessage: id)
        return r
    }
}

extension AppModel {
    @discardableResult
    func openDerivedChat(_ record: SessionRecord, from old: Session) -> Session? {
        guard !old.deleted, sessions.contains(where: { $0.id == old.id }) else { return nil }
        let fresh = Session(record: record)
        sessions.insert(fresh, at: 0)
        Workspace.shared.move(fresh.id, to: Workspace.shared.projectID(for: old.id))
        save(fresh)
        select(fresh)
        return fresh
    }
}

struct LongChatHint: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @StateObject private var preview = Box(false)
    @StateObject private var text = Box("")
    @StateObject private var returned = Box(Date())

    private var linked: Bool {
        model.sessions.contains { $0.chatState.continuedFrom == session.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !linked, let reading = LongChat.suggestion(session, now: returned.value) {
                HStack(alignment: .center, spacing: 10) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { explanation; start }.fixedSize()
                        VStack(alignment: .leading, spacing: 5) { explanation; start }
                    }
                    Button { session.chatState.dismissal = reading; model.save(session) } label: {
                        Image(systemName: "xmark").frame(width: 22, height: 22)
                    }
                    .foregroundStyle(Palette.text2).accessibilityLabel("Dismiss suggestion")
                }
                .font(Fonts.small).buttonStyle(.plain)
                .padding(.bottom, 8).frame(maxWidth: 680).padding(.horizontal, 24)
            }
        }
        .onAppear { returned.value = Date() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            returned.value = Date()
        }
        .sheet(isPresented: $preview.value) { editor }
    }

    private var explanation: some View {
        Text("This chat is getting long, so each reply uses more of your plan.")
            .foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
    }

    private var start: some View {
        Button("Continue in a new chat") {
            text.value = LongChat.summary(session)
            preview.value = true
        }.foregroundStyle(Palette.accent).fixedSize()
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Continue in a new chat").font(.title2.weight(.semibold))
            Text("Review the summary. Your folder, models and access stay the same.").foregroundStyle(Palette.text2)
            TextEditor(text: $text.value).font(Fonts.body).scrollContentBackground(.hidden).padding(10)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border))
            Label("Links to this chat · No model call", systemImage: "link").font(Fonts.small).foregroundStyle(Palette.text2)
            HStack {
                if !LongChat.betweenTasks(session) { Text("Waiting for this task to finish.").font(Fonts.small) }
                Spacer()
                Button("Cancel") { preview.value = false }.keyboardShortcut(.cancelAction)
                Button("Start new chat") {
                    guard !linked, let r = LongChat.continuation(session, summary: text.value) else { return }
                    preview.value = false
                    model.openDerivedChat(r, from: session)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(linked || !LongChat.betweenTasks(session) || text.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width: 540, height: 460).foregroundStyle(Palette.text).background(Palette.bg)
    }
}
