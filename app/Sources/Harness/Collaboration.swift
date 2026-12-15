import SwiftUI

// A collaboration is a session with two or more members. One speaks at a time: its model, engine
// and native session are loaded into the session's own fields, so everything a one-on-one has
// (streaming, steps, approvals, questions, plans, stop) works the same for whoever is speaking.

extension AppModel {
    /// Brings a model into the chat. `once`: it answers the next message with the chat so far, then leaves.
    @discardableResult
    func invite(_ modelId: String, to s: Session, once: Bool, leadSeen: Int? = nil) -> Member {
        if s.members.isEmpty {
            let me = Member(model: s.model, effort: s.effort, role: .lead, access: s.access, nativeId: s.claudeSessionId,
                            seen: [leadSeen, s.leadSeen, s.messages.count].compactMap { $0 }.min()!)
            s.leadSeen = nil
            s.members = [me]
            s.speaker = me.id
        }
        let effort = ModelChoice.efforts(for: modelId).contains { $0.0 == defaultEffort } ? defaultEffort : "medium"
        var m = Member(model: modelId, effort: effort, role: once ? .reviewer : .reviewer, access: .plan, once: once)
        // Asked before in this chat: it picks up its own thread and reads only what's new.
        if let g = s.guests.first(where: { $0.model == modelId }) {
            m.nativeId = g.nativeId; m.seen = g.seen; m.effort = g.effort
            m.contextUsed = g.contextUsed; m.contextWindow = g.contextWindow
        }
        if let warm = s.guestEngines.removeValue(forKey: modelId) {
            if let id = warm.sessionId { m.nativeId = id }
            s.engines[m.id] = warm
        }
        s.guests.removeAll { $0.model == modelId }
        s.members.append(m)
        if !once {
            s.messages.append(ChatMessage(author: .notice, text: "\(m.name) joined · this is now a collaboration"))
        }
        save(s)
        return m
    }

    func remove(_ id: UUID, from s: Session) {
        guard let i = s.members.firstIndex(where: { $0.id == id }), !s.isWorking || s.speaker != id else { return }
        let gone = s.members[i]
        if s.speaker == id, let other = s.members.first(where: { $0.id != id }) { load(other, in: s) }
        s.engines[id]?.shutdown(); s.engines[id] = nil
        s.members.remove(at: i)
        s.turns.removeAll { $0 == id }
        if s.target == id { s.target = nil }
        if gone.role == .lead, let i = s.members.indices.first { s.members[i].role = .lead }
        if !gone.once { s.messages.append(ChatMessage(author: .notice, text: "\(gone.name) left the session")) }
        if s.members.count == 1 {
            // Back to one-on-one with whoever's left. What it missed goes with your next message.
            let left = s.synced[0]
            if left.seen < s.messages.count { s.leadSeen = min(s.leadSeen ?? left.seen, left.seen) }
            s.members = []; s.target = nil
        }
        save(s)
    }

    func setRole(_ role: Member.Role, of id: UUID, in s: Session) {
        guard let i = s.members.firstIndex(where: { $0.id == id }) else { return }
        // One Lead: the old Lead becomes a Builder.
        if role == .lead, let j = s.members.firstIndex(where: { $0.role == .lead }), j != i { s.members[j].role = .builder }
        s.members[i].role = role
        let access: Access = role == .reviewer ? .plan : (s.members[i].access == .plan ? .ask : s.members[i].access)
        if s.speaker == id { setAccess(s, access) } else { s.members[i].access = access; s.engines[id]?.access = access }
        save(s)
    }

    func setMemberModel(_ modelId: String, of id: UUID, in s: Session) {
        guard let i = s.members.firstIndex(where: { $0.id == id }), Provider.of(modelId) == s.members[i].provider else { return }
        if s.speaker == id { setModel(s, model: modelId) } else { s.members[i].model = modelId; s.engines[id]?.model = modelId; save(s) }
    }

    /// Makes this member the speaker: puts the current one's settings and engine away, loads this one's.
    func load(_ m: Member, in s: Session) {
        guard s.speaker != m.id else { return }
        if let cur = s.members.firstIndex(where: { $0.id == s.speaker }) {
            s.members = s.synced
            s.members[cur].contextUsed = s.contextUsed; s.members[cur].contextWindow = s.contextWindow
            s.engines[s.members[cur].id] = s.engine
        }
        s.model = m.model; s.effort = m.effort; s.access = m.access; s.claudeSessionId = m.nativeId
        s.contextUsed = m.contextUsed; s.contextWindow = m.contextWindow
        s.engine = s.engines.removeValue(forKey: m.id)
        s.speaker = m.id
    }

    /// "@GPT @Grok have a look" → "@GPT @Grok ". Empty when the message opens with anything else.
    static func openingTags(_ text: String) -> String {
        let words = MessageRow.command(text).1
        return words.range(of: #"^\s*(?:@\S+(?:\s+|$))+"#, options: .regularExpression).map { String(words[$0]) } ?? ""
    }

    /// Who answers this message: @Everyone → all of them in turn (Lead, Builders, Reviewers);
    /// anyone named with @; else who it's sent to; else the Lead.
    func order(for text: String, in s: Session) -> [UUID] {
        if text.range(of: #"@everyone\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            let rank: [Member.Role: Int] = [.lead: 0, .builder: 1, .reviewer: 2]
            return s.members.filter { !$0.once }.enumerated()
                .sorted { (rank[$0.element.role]!, $0.offset) < (rank[$1.element.role]!, $1.offset) }.map(\.element.id)
        }
        // Only a tag that opens the message sends it there. Further in ("then @GPT reviews") it's part of
        // what you're asking, so the Lead still takes it and can plan around it.
        let opening = Self.openingTags(text)
        let named = opening.isEmpty ? [] : s.members.filter { m in
            let names = [m.name, m.provider.name, m.role.name, ModelChoice.displayName(nil, fallback: m.model)]
            return names.contains { opening.range(of: "@" + $0.replacingOccurrences(of: " ", with: ""), options: [.caseInsensitive]) != nil
                || text.lowercased().hasPrefix("@" + $0.lowercased()) }
        }
        if !named.isEmpty { return named.map(\.id) }
        if let t = s.target, s.members.contains(where: { $0.id == t }) { return [t] }
        // By default the Lead answers. The others come in when the Lead hands off to them,
        // or when there are changes to review, the way a group chat works.
        return [(s.members.first { $0.role == .lead } ?? s.members[0]).id]
    }

    /// You picked @Model: start it now, while you type, so the answer doesn't wait for it to start.
    func warmGuest(_ modelId: String, in s: Session) {
        guard modelId != s.model, !s.members.contains(where: { $0.model == modelId }) else { return }
        if let e = s.guestEngines[modelId] { e.prewarm(); return }
        let g = s.guests.first { $0.model == modelId }
        let effort = g?.effort ?? (ModelChoice.efforts(for: modelId).contains { $0.0 == defaultEffort } ? defaultEffort : "medium")
        let e = makeEngine(model: modelId, effort: effort, sessionId: g?.nativeId, in: s)
        e.access = .plan
        s.guestEngines[modelId] = e
        e.prewarm()
    }

    /// "@GPT …" in a one-on-one asks a model that isn't here yet, once.
    func askOnceIfNamed(_ text: String, in s: Session) {
        guard !s.messages.isEmpty || s.isCollab else { return }
        // A model by name ("@Fable", "@Opus"), typed rather than picked: that model, once.
        var asked: Set<Provider> = []
        for c in ModelChoice.claude + ModelChoice.gpt + ModelChoice.grok where c.id != s.model {
            let tag = "@" + c.name.replacingOccurrences(of: " ", with: "")
            guard text.range(of: NSRegularExpression.escapedPattern(for: tag) + #"\b"#, options: [.regularExpression, .caseInsensitive]) != nil,
                  !s.members.contains(where: { $0.model == c.id }) else { continue }
            invite(c.id, to: s, once: true, leadSeen: s.messages.count - 1)
            asked.insert(Provider.of(c.id))
        }
        for p in [Provider.openai, .claude, .grok] where (p != s.provider || s.isCollab) && !asked.contains(p) {
            guard text.range(of: "@" + p.agent, options: .caseInsensitive) != nil || text.range(of: "@" + p.name, options: .caseInsensitive) != nil,
                  !s.members.contains(where: { $0.provider == p }) else { continue }
            // The model you're talking to hasn't seen this message: it went to the guest.
            invite(ModelChoice.everyday(p), to: s, once: true, leadSeen: s.messages.count - 1)
        }
    }

    /// The next member in line takes its turn with everything it hasn't seen yet.
    func nextTurn(_ s: Session, files: [URL] = []) {
        guard !s.turns.isEmpty, let m = s.members.first(where: { $0.id == s.turns.first }) else { s.turns = []; return }
        s.turns.removeFirst()
        load(m, in: s)
        // Say what it's doing while it gets ready, so the wait isn't a blank.
        let unseen = max(0, s.messages.count - m.seen)
        let ready = s.engine?.sessionId != nil && m.nativeId != nil
        let reading = "Reading \(m.seen == 0 ? "the chat" : "what's new") · \(unseen) \(unseen == 1 ? "message" : "messages")"
        s.state = .working(since: Date(), activity: ready ? reading : "Starting \(m.name)")
        s.catchUpLine = reading
        later(8) { [weak s] in
            guard let s, case let .working(since, a) = s.state, a == "Starting \(m.name)" else { return }
            s.state = .working(since: since, activity: "Starting \(m.name) · connecting your tools")
        }
        s.live = ""; s.liveSteps = []; s.liveThinking = ""; s.thoughtSeconds = 0; s.thinkingSince = nil; s.liveTokens = 0
        s.liveModelName = ModelChoice.displayName(nil, fallback: s.model)
        let what = s.messages.last { $0.author == .you }?.text ?? ""
        checkpointThen(s, who: "Before \(m.provider.agent)", what: what) { [weak self] in
            guard let self, s.isWorking, s.speaker == m.id else { return }
            do {
                let prompt = self.prompt(for: m, in: s)
                // A hand-off: it reads what the others said since its last turn, not their tool work.
                let own: (ChatMessage) -> Bool = { $0.speaker == m.model && $0.role == (m.once ? "Asked once" : m.role.name) }
                let unseen = s.messages.dropFirst(min(m.seen, s.messages.count))
                if let h = Self.handoff(unseen, sent: prompt, own: own), !h.from.isEmpty || h.messages > 1 { s.pendingHandoff = h }
                try self.engine(for: s).send(prompt, attachments: files)
            } catch {
                self.finish(s, error: error.localizedDescription)
            }
        }
    }

    /// Messages as a model reads them, skipping its own. `brief`: older messages shortened, so a model
    /// joining a long chat reads it in one quick pass; the latest stay word for word.
    static func lines(_ msgs: ArraySlice<ChatMessage>, skipping own: ((ChatMessage) -> Bool)? = nil, brief: Bool = false) -> [String] {
        let keepWhole = msgs.count - 6
        func clip(_ t: String, _ n: Int) -> String { t.count > n ? String(t.prefix(n)) + " […]" : t }
        return msgs.enumerated().compactMap { i, msg -> String? in
            let short = brief && i < keepWhole
            switch msg.author {
            case .you: return "User: \(short ? clip(msg.forModel, 800) : msg.forModel)"
            case .claude:
                if own?(msg) == true { return nil }
                let who = msg.speaker.map { Provider.of($0).agent } ?? (msg.modelName ?? "Assistant")
                if short {
                    let did = (msg.steps ?? []).filter { [.edit, .command, .web, .browser].contains($0.kind) }.prefix(6).map(\.title)
                    return "\(who)\(msg.role.map { " (\($0))" } ?? ""): \(clip(msg.text, 500))" + (did.isEmpty ? "" : "\n[did: \(did.joined(separator: "; "))]")
                }
                return "\(who)\(msg.role.map { " (\($0))" } ?? ""): \(msg.text)" + (msg.toolWork.map { "\n" + $0 } ?? "")
            case .notice: return msg.text.contains("joined") || msg.text.contains("left") ? "[\(msg.text)]" : nil
            }
        }
    }

    /// What the model you talk to missed while a guest answered, put before your next message.
    func catchUp(_ s: Session, before mine: ChatMessage) -> String? {
        guard let seen = s.leadSeen else { return nil }
        s.leadSeen = nil
        let end = s.messages.lastIndex { $0.id == mine.id } ?? s.messages.count
        guard seen < end else { return nil }
        let missed = Self.lines(s.messages[seen..<end])
        guard !missed.isEmpty else { return nil }
        return """
        <missed>
        While you were away, other models in this Meldryn chat were asked to answer. You didn't see this part:

        \(missed.joined(separator: "\n\n"))
        </missed>
        """
    }

    /// Who's here, what's new since this member last spoke, and that it's their turn.
    func prompt(for m: Member, in s: Session) -> String {
        let roster = s.members.map { o in
            "- \(o.name) (\(ModelChoice.displayName(nil, fallback: o.model))), \(o.once ? "asked for this one answer" : o.role.name): \(o.once ? "answers once, then leaves." : o.role.job)"
        }.joined(separator: "\n")
        let unseen = s.messages.dropFirst(min(m.seen, s.messages.count))
        // A long chat, read for the first time: the summary, older messages shortened, the latest in full.
        let brief = m.seen == 0 && unseen.count > 10
        var new = Self.lines(unseen, skipping: { msg in
            msg.speaker == m.model && msg.role == (m.once ? "Asked once" : m.role.name)
        }, brief: brief)
        if brief, let sum = s.summary?.text, !sum.isEmpty {
            new.insert("Summary of the chat so far: \(sum)\n(Older messages are shortened with […]; the latest are in full.)", at: 0)
        }
        let who = m.once ? "asked to give one answer" : "the \(m.role.name)"
        // A step of the team's plan: just that step, and a summary at the end.
        if let step = stepInstructions(for: m, in: s) {
            return """
            <collaboration>
            You're in a group chat in Meldryn with the user and other AI models. You are \(m.name), \(who).
            Who's here:
            \(roster)
            \(m.seen == 0 ? "The chat so far" : "New since your last turn"):

            \(new.joined(separator: "\n\n"))
            </collaboration>

            \(step)\(m.role == .reviewer ? " Don't change files." : "")
            """
        }
        return """
        <collaboration>
        You're in a group chat in Meldryn with the user and other AI models. You are \(m.name), \(who).
        Who's here:
        \(roster)
        \(m.seen == 0 ? "The chat so far" : "New since your last turn"):

        \(new.joined(separator: "\n\n"))
        </collaboration>

        It's your turn. Answer the user directly, as \(m.name). Build on what the others said instead of repeating it.\
        \(m.role == .lead && !m.once
            ? " The others only speak when you hand off: write @Name (for example @\(s.members.first { $0.id != m.id }.map { MemberChips.label($0, in: s) } ?? "GPT")) when one of them should do or check something. Don't hand off for small talk or when you can answer alone."
            : " If you have nothing useful to add, reply with only PASS and it won't be shown. Hand off with @Name only when someone else must act.")\
        \(m.role == .reviewer || m.once ? " Don't change files." : "")\(planInstructions(for: m, in: s) ?? "")
        """
    }

    /// Whether the files differ from the checkpoint taken before this turn. Outside git there's no
    /// checkpoint, so it goes by what the commands look like.
    func filesChanged(_ s: Session, commands: [String], _ then: @escaping (Bool) -> Void) {
        guard let root = s.gitRoot, !root.isEmpty, let before = s.checkpoints.last?.tree else {
            let writes = #"\bsed\s+-i|\btee\s|\bapply_patch\b|>>?\s*["']?[\w./~$-]+\.\w+"#
            then(commands.contains { $0.range(of: writes, options: .regularExpression) != nil })
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let now = Git.snapshot(root, message: "Harness: after a turn")?.tree
            DispatchQueue.main.async { then(now != nil && now != before) }
        }
    }

    /// After a member's reply: mark what it has seen, let a once-only guest leave, then the next one goes.
    func turnEnded(_ s: Session, stopped: Bool, failed: Bool) {
        guard s.isCollab || s.members.count > 0, let id = s.speaker, let i = s.members.firstIndex(where: { $0.id == id }) else { return }
        s.members = s.synced
        // A plan step: the plan says who goes next, not hand-offs.
        let wasStep = stepEnded(s, speaker: id, stopped: stopped, failed: failed)
        // The Lead's reply may propose a plan for the team.
        if !wasStep, !stopped, !failed, s.members[i].role == .lead, !s.members[i].once, let last = s.messages.indices.last,
           s.messages[last].author == .claude { takePlan(from: last, in: s, lead: s.members[i]) }
        // "Nothing to add": the reply is dropped rather than shown.
        if wasStep || s.messages.last?.planned == true {
        } else if let last = s.messages.last, last.author == .claude, last.speaker == s.members[i].model,
           last.text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("PASS"), last.text.count < 12, (last.steps ?? []).isEmpty {
            s.messages.removeLast()
        } else if !stopped && !failed, let last = s.messages.last, last.author == .claude {
            // Who comes in next: anyone this reply handed off to with @, and the Reviewer when files changed.
            s.hops += 1
            if s.hops < s.members.count * 2 {
                for m in s.members where m.id != id && !m.once && !s.turns.contains(m.id) {
                    let names = [m.name, MemberChips.label(m, in: s), m.role.name]
                    let named = names.contains { last.text.range(of: "@" + $0, options: .caseInsensitive) != nil }
                    let review = m.role == .reviewer && (last.steps ?? []).contains { $0.kind == .edit }
                    if named || review { s.turns.append(m.id) }
                }
                // Files changed by a command aren't edit steps: look at the files themselves.
                let idle = s.members.filter { $0.id != id && !$0.once && $0.role == .reviewer && !s.turns.contains($0.id) }.map(\.id)
                let commands = (last.steps ?? []).filter { $0.kind == .command }.compactMap(\.detail)
                if !idle.isEmpty, !commands.isEmpty {
                    filesChanged(s, commands: commands) { [weak self, weak s] changed in
                        guard changed, let self, let s, let at = s.messages.firstIndex(where: { $0.id == last.id }),
                              !s.messages[at...].contains(where: { $0.author == .you }) else { return }
                        s.turns += idle.filter { r in !s.turns.contains(r) && s.speaker != r && s.members.contains { $0.id == r } }
                        if !s.isWorking, !s.turns.isEmpty { self.nextTurn(s) }
                    }
                }
            }
        }
        s.members[i].seen = s.messages.count
        if stopped || failed { s.turns = [] }
        if s.members[i].once {
            let lead = s.members.first { $0.role == .lead } ?? s.members[0]
            if s.speaker == id { load(lead, in: s) }
            // Kept, not closed: asked again, it answers from its own warm thread.
            if var g = s.members.first(where: { $0.id == id }) {
                g.once = true
                s.guests.removeAll { $0.model == g.model }
                s.guests.append(g)
                if let e = s.engines.removeValue(forKey: id) { s.guestEngines[g.model] = e }
            }
            remove(id, from: s)
        }
        if !s.turns.isEmpty { nextTurn(s) }
        // A running plan carries on once nobody else is speaking (after a message of yours, say).
        else if s.plan?.phase == .running {
            later(0) { [weak self, weak s] in if let self, let s { self.runNextStep(s) } }
        }
    }
}

// MARK: Header: who's in the chat

/// The members as chips (click for role, model, remove), then Invite.
struct MemberChips: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @StateObject private var open = Box<UUID?>(nil)
    @StateObject private var inviting = Box(false)

    var body: some View {
        HStack(spacing: 8) {
            if session.isCollab {
                // Full chips when they fit; logos only when the window is narrow. Never squeezed.
                ViewThatFits(in: .horizontal) {
                    chips(full: true)
                    chips(full: false)
                }
            }
            SecondaryButton(label: session.isCollab ? "Invite" : "Invite a model", icon: "person.2") { inviting.value = true }
                .popover(isPresented: $inviting.value, arrowEdge: .bottom) { InviteMenu(session: session) { inviting.value = false } }
                .help("Bring another model into this chat")
        }
    }
}

extension MemberChips {
    func chips(full: Bool) -> some View {
        HStack(spacing: 8) {
            ForEach(session.synced.filter { !$0.once }) { m in
                let label = Self.label(m, in: session)
                Button { open.value = m.id } label: {
                    HStack(spacing: 8) {
                        if session.isWorking && session.speaker == m.id { LevelBars(color: Palette.accent) } else { Avatar(provider: m.provider, size: 20) }
                        if full {
                            Text(label).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                            Text(m.role.name).font(Fonts.small).foregroundStyle(Palette.text2)
                        }
                    }
                    .lineLimit(1).fixedSize()
                    .padding(.leading, full ? 8 : 6).padding(.trailing, full ? 12 : 6).frame(height: 32)
                    .overlay(Capsule().strokeBorder(session.speaker == m.id && session.isWorking ? Palette.accent : Palette.border))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("\(label) · \(m.role.name)")
                .popover(isPresented: Binding(get: { open.value == m.id }, set: { if !$0 { open.value = nil } }), arrowEdge: .bottom) {
                    MemberMenu(session: session, member: m) { open.value = nil }
                }
            }
        }
        .fixedSize()
    }

    /// "Claude", or the model's name when two members come from the same company ("Opus", "Sonnet").
    static func label(_ m: Member, in s: Session) -> String {
        s.members.filter { !$0.once && $0.provider == m.provider }.count > 1 ? ModelChoice.displayName(nil, fallback: m.model) : m.name
    }
}

/// Bring in: a model, then Ask once or Join the session.
struct InviteMenu: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let close: () -> Void
    @StateObject private var join = Box(true)

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Bring in").font(Fonts.small).foregroundStyle(Palette.text2).padding(.horizontal, 8).padding(.top, 4)
            ForEach(options, id: \.0) { id, name, detail, provider in
                Button {
                    let m = model.invite(id, to: session, once: !join.value)
                    if !join.value { session.target = nil; _ = m }
                    close()
                } label: {
                    HStack(spacing: 12) {
                        Avatar(provider: provider, size: 20)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(name).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                            Text(detail).font(Fonts.small).foregroundStyle(Palette.text2)
                        }
                        Spacer()
                    }
                    .padding(8).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Segmented(options: [("Ask once", false), ("Join the session", true)], selected: join.value) { join.value = $0 }
                .padding(.top, 4)
            Text(join.value ? "It joins as a Reviewer and sees the whole chat. Change its role from its name at the top."
                 : "It answers your next message with the chat so far, then leaves. \(session.current?.name ?? session.provider.agent) stays in charge.")
                .font(Fonts.small).foregroundStyle(Palette.text3).fixedSize(horizontal: false, vertical: true).padding(8)
        }
        .padding(8).frame(width: 320)
    }

    /// The other company's everyday model first, then a second opinion from the same company.
    private var options: [(String, String, String, Provider)] {
        var list: [(String, String, String, Provider)] = []
        for p in [Provider.openai, .grok, .claude] {
            let here = session.isCollab ? session.members.contains { $0.provider == p } : session.provider == p
            guard !here else { continue }
            let id = ModelChoice.everyday(p)
            list.append((id, ModelChoice.displayName(nil, fallback: id), "\(p.name) · via \(p.tool)", p))
        }
        for c in ModelChoice.claude where c.id != session.model && !session.members.contains(where: { $0.model == c.id }) && ["opus", "sonnet"].contains(c.id) {
            list.append((c.id, c.name, "Claude · via Claude Code", .claude))
        }
        return list
    }
}

/// A member's role, model and Remove.
struct MemberMenu: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let member: Member
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Avatar(provider: member.provider, size: 28)
                VStack(alignment: .leading, spacing: 0) {
                    Text(member.name).font(Fonts.bodyStrong).foregroundStyle(Palette.text)
                    Text("\(ModelChoice.displayName(nil, fallback: member.model)) · \(member.access.name) · via \(member.provider.tool)")
                        .font(Fonts.small).foregroundStyle(Palette.text2)
                }
            }
            .padding(8)
            Text("Role").font(Fonts.small).foregroundStyle(Palette.text2).padding(.horizontal, 8)
            Segmented(options: Member.Role.allCases.map { ($0.name, $0) }, selected: member.role) { model.setRole($0, of: member.id, in: session) }
            Text(member.role.job).font(Fonts.small).foregroundStyle(Palette.text3).padding(.horizontal, 8).padding(.vertical, 4)
            Rectangle().fill(Palette.border).frame(height: 1).padding(.vertical, 4)
            ForEach(ModelChoice.list(for: member.provider)) { c in
                Button { model.setMemberModel(c.id, of: member.id, in: session) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(c.name).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                            Text(c.hint).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
                        }
                        Spacer()
                        if c.id == member.model { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.accent) }
                    }
                    .padding(8)
                    .background(c.id == member.model ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Rectangle().fill(Palette.border).frame(height: 1).padding(.vertical, 4)
            Button { close(); model.remove(member.id, from: session) } label: {
                Text("Remove from session").font(Fonts.smallStrong).foregroundStyle(Palette.red).padding(8).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.isWorking && session.speaker == member.id)
        }
        .padding(8).frame(width: 320)
    }
}

/// Who your message goes to: the Lead (default), or one member. @Everyone asks them all.
struct TargetMenu: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Send to").font(Fonts.small).foregroundStyle(Palette.text2).padding(.horizontal, 8).padding(.top, 4)
            let lead = session.synced.first { $0.role == .lead }
            row(nil, "\(lead.map { MemberChips.label($0, in: session) } ?? "Lead") · Lead", "Answers, and brings the others in when needed")
            ForEach(session.synced.filter { !$0.once && $0.id != lead?.id }) { m in
                row(m.id, "\(MemberChips.label(m, in: session)) · \(m.role.name)", "Only \(MemberChips.label(m, in: session)) answers")
            }
            Text("Type @Everyone for all of them to answer, or @\(session.members.last.map { MemberChips.label($0, in: session) } ?? "GPT") for one.")
                .font(Fonts.small).foregroundStyle(Palette.text3).padding(8)
        }
        .padding(8).frame(width: 320)
    }

    private func row(_ id: UUID?, _ title: String, _ detail: String) -> some View {
        Button { session.target = id; close() } label: {
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                    Text(detail).font(Fonts.small).foregroundStyle(Palette.text2)
                }
                Spacer()
                if session.target == id { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.accent) }
            }
            .padding(8)
            .background(session.target == id ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Two to four choices in a pill, like the thinking control.
struct Segmented<T: Equatable>: View {
    let options: [(String, T)]
    let selected: T
    let pick: (T) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in
                let on = options[i].1 == selected
                Button { pick(options[i].1) } label: {
                    Text(options[i].0).font(Fonts.smallStrong).foregroundStyle(on ? Palette.text : Palette.text2)
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .background(on ? Palette.bg : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(on ? Palette.borderStrong : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4).background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// "Next: GPT reviews", under the live reply.
struct NextUp: View {
    let session: Session
    var body: some View {
        if let id = session.turns.first, let m = session.members.first(where: { $0.id == id }) {
            Text("Next: \(m.name) \(m.once ? "answers" : m.role == .reviewer ? "reviews" : m.role == .builder ? "builds on it" : "answers")")
                .font(Fonts.small).foregroundStyle(Palette.text2)
                .padding(.horizontal, 12).frame(height: 28)
                .overlay(Capsule().strokeBorder(Palette.border))
                .frame(maxWidth: .infinity)
        }
    }
}

// MARK: @ to bring in a model

/// Someone you can @: a model not in the chat (asked once, or invited to stay), or a member.
struct Mention: Equatable, Identifiable {
    var model: String
    var name: String          // what the tag says: "GPT", "Claude", "Opus"
    var detail: String
    var member: UUID?         // already in the chat
    var here = false          // the model you're already talking to one-on-one
    var stay = false          // ⇧Return: invited to stay, not asked once
    var everyone = false      // @Everyone: every member answers in turn
    var id: String { model + (member?.uuidString ?? "") }
    var provider: Provider { Provider.of(model) }

    /// Tag names that turn into a logo tag in your messages.
    static let names = ["Everyone", "GPT", "Claude", "Grok", "Opus", "Sonnet", "Haiku", "Fable"]

    static func options(for s: Session, usage: (Provider) -> String?) -> [Mention] {
        var list: [Mention] = []
        if s.isCollab {
            list.append(Mention(model: "everyone", name: "Everyone", detail: "Each model in this chat answers in turn", everyone: true))
            for m in s.members where !m.once {
                list.append(Mention(model: m.model, name: m.name, detail: "\(ModelChoice.displayName(nil, fallback: m.model)) · \(m.role.name) · in this chat", member: m.id))
            }
        } else {
            list.append(Mention(model: s.model, name: s.provider.agent, detail: "\(ModelChoice.displayName(nil, fallback: s.model)) · in this chat", here: true))
        }
        // Each company not in the chat yet, by its everyday model.
        for p in [Provider.openai, .grok, .claude] {
            let here = s.isCollab ? s.members.contains { $0.provider == p } : s.provider == p
            guard !here else { continue }
            let id = ModelChoice.everyday(p)
            list.append(Mention(model: id, name: p.agent, detail: [ModelChoice.displayName(nil, fallback: id), p.name, usage(p)].compactMap { $0 }.joined(separator: " · ")))
        }
        for c in ["opus", "fable"] where s.model != c && !s.members.contains(where: { $0.model == c }) {
            list.append(Mention(model: c, name: c.capitalized, detail: "Claude · a second opinion"))
        }
        // Who you can bring in first; the model you're already with sits last, greyed.
        return list.filter { !$0.here } + list.filter(\.here)
    }

    static func matches(_ list: [Mention], query: String) -> [Mention] {
        query.isEmpty ? list : list.filter { $0.name.lowercased().hasPrefix(query.lowercased()) || $0.detail.lowercased().contains(query.lowercased()) }
    }
}

/// The @ menu above the message bar: logo, name, what it is; Return asks once, ⇧Return invites it to stay.
struct MentionMenu: View {
    let items: [Mention]
    let selected: Int
    let pick: (Mention, Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items.indices, id: \.self) { i in
                let m = items[i]
                Button { pick(m, false) } label: {
                    HStack(spacing: 12) {
                        if m.everyone {
                            Image(systemName: "person.2.fill").font(.system(size: 11)).foregroundStyle(Palette.text2)
                                .frame(width: 24, height: 24).background(Palette.surface2, in: Circle())
                        } else {
                            Avatar(provider: m.provider, size: 24).opacity(m.here ? 0.5 : 1)
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            Text(m.name).font(Fonts.smallStrong).foregroundStyle(m.here ? Palette.text3 : Palette.text)
                            Text(m.detail).font(Fonts.small).foregroundStyle(m.here ? Palette.text3 : Palette.text2).lineLimit(1)
                        }
                        Spacer()
                        if i == selected && !m.here {
                            Text(m.member == nil ? "↩ ask once" : "↩ ask").font(Fonts.small).foregroundStyle(Palette.text3)
                        }
                    }
                    .padding(.horizontal, 12).frame(height: 44)
                    .background(i == selected ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(m.here)
            }
            Text("Return asks once · ⇧Return invites it to stay").font(Fonts.small).foregroundStyle(Palette.text3)
                .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 4)
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 12).fill(Palette.surface).shadow(color: .black.opacity(0.35), radius: 16, y: 8))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }
}

/// A model's tag: its logo and name in a soft blue pill. In the bar it has an ×.
struct ModelTag: View {
    let name: String
    var remove: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 4) {
            if name == "Everyone" {
                Image(systemName: "person.2.fill").font(.system(size: 9)).foregroundStyle(Palette.accent).frame(width: 16, height: 16)
                    .background(Palette.surface, in: Circle())
            } else {
                Avatar(provider: Provider.of(name.lowercased() == "claude" ? "sonnet" : name.lowercased()), size: 16)
            }
            Text(name).font(Fonts.smallStrong).foregroundStyle(Palette.accent)
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.accent)
                }
                .buttonStyle(.plain).help("Remove")
            }
        }
        .padding(.leading, 4).padding(.trailing, 8).frame(height: 24)
        .background(Palette.accentSoft, in: Capsule())
    }
}

/// Tags inside a sentence: "then @GPT reviews". The words stay as typed; this lies over them and draws
/// each tag with its logo where the "@" is. Text is laid out again the same way to find each spot.
struct TagOverlay: View {
    let text: String
    var spacing: CGFloat = 0
    /// Still being typed: a tag at the very end isn't one until something follows it.
    var typing = false
    var ground = Palette.surface

    struct Spot { let name: String; let rect: CGRect; let at: CGFloat }   // at: how wide the "@" is
    static let font = NSFont(name: "Geist-Regular", size: 14) ?? .systemFont(ofSize: 14)
    private static let pattern = try! NSRegularExpression(pattern: "(?<![^\\s(])@(" + Mention.names.joined(separator: "|") + ")(?![A-Za-z0-9_-])", options: .caseInsensitive)

    static func tags(in text: String, typing: Bool = false) -> [(name: String, range: NSRange)] {
        guard text.contains("@") else { return [] }
        let ns = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            if typing, NSMaxRange(m.range) == ns.length { return nil }
            let said = ns.substring(with: m.range(at: 1))
            return (Mention.names.first { $0.lowercased() == said.lowercased() } ?? said, m.range)
        }
    }

    private func spots(_ width: CGFloat) -> [Spot] {
        let found = Self.tags(in: text, typing: typing)
        guard !found.isEmpty, width > 0 else { return [] }
        let style = NSMutableParagraphStyle(); style.lineSpacing = spacing
        let storage = NSTextStorage(string: text, attributes: [.font: Self.font, .paragraphStyle: style])
        let layout = NSLayoutManager(), box = NSTextContainer(size: CGSize(width: width + 0.5, height: .greatestFiniteMagnitude))
        box.lineFragmentPadding = 0
        layout.addTextContainer(box); storage.addLayoutManager(layout)
        return found.map { t in
            func rect(_ r: NSRange) -> CGRect { layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: r, actualCharacterRange: nil), in: box) }
            var all = rect(t.range); all.size.height = layout.defaultLineHeight(for: Self.font)
            return Spot(name: t.name, rect: all, at: rect(NSRange(location: t.range.location, length: 1)).width)
        }
    }

    var body: some View {
        if text.contains("@") {
            GeometryReader { g in
                ForEach(Array(spots(g.size.width).enumerated()), id: \.offset) { _, s in
                    if s.rect.maxY <= g.size.height + 2 {
                        HStack(spacing: 0) {
                            Group {
                                if s.name == "Everyone" {
                                    Image(systemName: "person.2.fill").font(.system(size: 8)).foregroundStyle(Palette.accent)
                                } else {
                                    Avatar(provider: Provider.of(s.name == "Claude" ? "sonnet" : s.name.lowercased()), size: 14)
                                }
                            }
                            .frame(width: s.at)
                            Text(s.name).font(.custom("Geist", size: 14)).foregroundStyle(Palette.accent).fixedSize()
                        }
                        .frame(width: s.rect.width + 4, height: s.rect.height + 2)
                        .background(Palette.accentSoft, in: RoundedRectangle(cornerRadius: 6))
                        .background(ground, in: RoundedRectangle(cornerRadius: 6))
                        .offset(x: s.rect.minX - 2, y: s.rect.minY - 1)
                    }
                }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

// MARK: Access in a collaboration: each member has its own

extension AppModel {
    func setAccess(_ a: Access, of id: UUID, in s: Session) {
        guard let i = s.members.firstIndex(where: { $0.id == id }) else { return }
        if s.speaker == id { setAccess(s, a) } else { s.members[i].access = a; s.engines[id]?.access = a; save(s) }
    }
}

/// "What each model can do without asking": a row per member (and one for everyone); a row opens to its choices.
struct CollabAccessMenu: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let close: () -> Void
    @StateObject private var openRow = Box<String?>(nil)

    var body: some View {
        let members = session.synced.filter { !$0.once }
        let fullAllowed = UserDefaults.standard.bool(forKey: "allowFullAccess")
        VStack(alignment: .leading, spacing: 4) {
            Text("What each model can do without asking").font(Fonts.small).foregroundStyle(Palette.text2)
                .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 4)
            row(key: "all", icon: nil, title: "Everyone", current: Self.summary(members)) { a in
                for m in members { model.setAccess(a, of: m.id, in: session) }
            }
            Rectangle().fill(Palette.border).frame(height: 1).padding(.vertical, 4)
            ForEach(members) { m in
                row(key: m.id.uuidString, icon: m.provider, title: "\(MemberChips.label(m, in: session)) · \(m.role.name)", current: m.access) { a in
                    model.setAccess(a, of: m.id, in: session)
                }
            }
            if !fullAllowed {
                Text("Full access: turn on in Settings › Permissions").font(Fonts.small).foregroundStyle(Palette.text3).padding(8)
            }
        }
        .padding(8).frame(width: 340)
    }

    /// One member's level, or everyone's when they match.
    static func summary(_ ms: [Member]) -> Access? { Set(ms.map(\.access)).count == 1 ? ms.first?.access : nil }

    @ViewBuilder
    private func row(key: String, icon: Provider?, title: String, current: Access?, pick: @escaping (Access) -> Void) -> some View {
        let open = openRow.value == key
        Button { openRow.value = open ? nil : key } label: {
            HStack(spacing: 8) {
                if let icon { Avatar(provider: icon, size: 20) } else { Image(systemName: "person.2").font(.system(size: 12)).foregroundStyle(Palette.text2).frame(width: 20) }
                Text(title).font(Fonts.smallStrong).foregroundStyle(Palette.text).lineLimit(1)
                Spacer()
                Text(current?.name ?? "Mixed").font(Fonts.small).foregroundStyle(Palette.text2)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.text2)
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .padding(.horizontal, 8).frame(height: 36)
            .background(open ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if open {
            let fullAllowed = UserDefaults.standard.bool(forKey: "allowFullAccess")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Access.allCases.filter { $0 != .full || fullAllowed }, id: \.self) { a in
                    Button { pick(a); openRow.value = nil } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(a.name).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                                Text(a.hint).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
                            }
                            Spacer()
                            if current == a { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.accent) }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4).padding(.leading, 28)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
