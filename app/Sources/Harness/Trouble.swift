import SwiftUI

/// Why a reply didn't come, told apart so you know what to do about it. The tool's own words are always kept.
enum Trouble: Equatable {
    case limit, signIn, network, busy, model, long, declined, missing, crashed, closed, access, other

    static let closedWords = "Meldryn closed before this was finished."

    /// In order: the first that fits wins. A used-up plan often arrives as a web error too, so it goes first.
    private static let signs: [(Trouble, String)] = [
        (.closed, "^meldryn closed before"),
        (.access, "^stopped so grok.s new access applies"),
        (.crashed, "closed unexpectedly"),
        (.missing, #"isn.t installed|not installed|command not found|no such file or directory.*(claude|codex|grok)"#),
        (.signIn, #"not logged in|please run /login|log ?in again|sign(ed)? ?(in|out)|unauthori[sz]ed|\b401\b|authentication|(invalid|expired|revoked)[\w ]*(token|api key|credentials)|token[\w ]* (expired|revoked|invalid)|refresh token|oauth"#),
        (.long, #"prompt is too long|context[ _](length|window)[\w ]*(exceed|full|limit)|maximum context|ran out of room|input is too long|too many tokens"#),
        (.model, #"model[\w .\-"'`:]*(not found|not available|unavailable|not supported|does not exist|doesn.t exist|no longer)|(unknown|invalid|unsupported) model|model_not_found|no access to[\w .\-]*model|not have access to[\w .\-"'`:]*model"#),
        (.declined, #"declined to answer|content policy|usage policy|refus(ed|al)"#),
        (.network, #"network|internet|offline|connection (refused|reset|closed|error|lost|timed out)|could ?n.t connect|unable to connect|failed to connect|error sending request|stream disconnected|dns|enotfound|econn|etimedout|timed out|fetch failed|socket"#),
        (.busy, #"overloaded|\b(500|502|503|504|529)\b|internal (server )?error|server error|service unavailable|bad gateway|temporarily unavailable|at capacity|high demand|rate.?limit|\b429\b|too many requests|had a problem and didn.t say what"#),
    ]

    static func of(_ error: String) -> Trouble {
        if PlanLimit.hit(error) { return .limit }
        return signs.first { error.range(of: $0.1, options: [.regularExpression, .caseInsensitive]) != nil }?.0 ?? .other
    }

    func title(_ who: String) -> String {
        switch self {
        case .limit: "\(who)’s limit is used up"
        case .signIn: "\(who) needs you to sign in again"
        case .network: "Couldn’t reach \(who)"
        case .busy: "\(who)’s service is having trouble"
        case .model: "This model isn’t available to you"
        case .long: "This chat is too long for \(who)"
        case .declined: "\(who) declined to answer"
        case .missing: "\(who)’s tool isn’t installed"
        case .crashed: "\(who) closed unexpectedly"
        case .closed: "Meldryn closed before this was finished"
        case .access: "\(who) stopped because its access changed"
        case .other: "\(who) couldn’t finish"
        }
    }

    var advice: String {
        switch self {
        case .limit: "It will answer again once your plan resets."
        case .signIn: "Sign in from Settings, then try again."
        case .network: "Check your internet connection, then try again."
        case .busy: "The problem is on its side, not yours. Try again in a minute, or ask another model."
        case .model: "Pick another model for this chat, or ask another one now."
        case .long: "Send /compact to shorten it, or ask another model."
        case .declined: "Try wording it differently, or ask another model."
        case .missing: "Install it and sign in once, then try again."
        case .crashed, .closed: "What it did so far is kept."
        case .access: "Send a message to carry on."
        case .other: "Try again, or ask another model."
        }
    }

    /// Whether another model could do better. Your own connection being down stops them all.
    var othersCan: Bool { self != .network && self != .closed }
    /// Whether another model may take over by itself, if you allow that. Not for a refusal: that's yours to read.
    var coverable: Bool { [.limit, .signIn, .busy, .model, .long, .missing, .crashed, .other].contains(self) }
}

// MARK: Picking up after a failure

extension Access {
    func limited(to limit: Access?) -> Access {
        guard let limit else { return self }
        if self == .plan || limit == .plan { return .plan }
        if self == .ask || limit == .ask { return .ask }
        if self == .acceptEdits || limit == .acceptEdits { return .acceptEdits }
        if self == .auto || limit == .auto { return .auto }
        return .full
    }
}

extension Session {
    var turnAccess: Access { current?.role == .reviewer ? .plan : access.limited(to: takeoverAccess).limited(to: linkedAccess) }
}

extension AppModel {
    /// Bringing in a model you didn't invite is off unless you turn it on in Settings.
    static var coverByItself: Bool { UserDefaults.standard.bool(forKey: "coverByItself") }
    /// A team picks up its own work, unless you turn that off.
    static var teamCovers: Bool { UserDefaults.standard.object(forKey: "teamCovers") as? Bool ?? true }

    /// Who in the team takes over from a member that couldn't answer: one with the same job, else the Lead, else
    /// anyone. Never one that would need more access than it has, or whose company has already failed.
    /// `waits`: it's for a step of the plan, which can wait for someone who's busy on another.
    func teammate(for gone: Member, in s: Session, waits: Bool) -> Member? {
        let able = s.synced.filter { m in
            m.id != gone.id && !m.once && m.provider != gone.provider && !s.covered.contains(m.provider)
                && (gone.access == .plan || m.access != .plan) && PlanLimit.full(usage(for: m.provider)) == nil
                && (waits || !s.sideRuns.contains { $0.member == m.id })
        }
        return able.first { $0.role == gone.role } ?? able.first { $0.role == .lead } ?? able.first
    }

    /// Runs the turn that failed again, with the same model or another, and keeps everything done before it:
    /// your message, what others finished, who's waiting for the result and who was next.
    func recover(_ failed: UUID, with id: String, in s: Session, why: String? = nil, limit: Access? = nil) {
        guard !s.isWorking, !s.deleted, let at = s.messages.firstIndex(where: { $0.id == failed }) else { return }
        let preceding = s.messages[..<at]
        let mine = preceding.lastIndex { $0.author == .you && $0.heard != true } ?? preceding.lastIndex { $0.author == .you }
        guard mine != nil || s.chatState.handoff != nil else { return }
        let request = mine.map { s.messages[$0] }
        let lost = s.messages[at], same = lost.speaker == id || lost.speaker == nil && s.model == id
        let kept = !lost.text.isEmpty || !(lost.steps ?? []).isEmpty
        let files = kept ? [] : (request?.files ?? []).map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        let was = s.synced.first { $0.model == lost.speaker }
        guard lost.linked != true, request?.linked != true else { return }
        let ceiling = (limit ?? was?.access ?? (lost.speaker == nil ? s.access : .plan)).limited(to: lost.retryAccess)
        if !kept { s.retainUsage(lost); s.messages.remove(at: at) }
        s.retrying = true

        let solo = s.members.isEmpty
        let stand: Member
        let existing = s.synced.first { $0.model == id }
        if let existing { stand = existing }
        else { stand = invite(id, to: s, once: solo || was == nil || was?.once == true, leadSeen: solo ? (mine ?? 0) : nil) }
        guard let i = s.members.firstIndex(where: { $0.id == stand.id }) else { return }
        // It does the same job, so it may do what the one it stands in for was allowed to.
        let builds = ceiling != .plan && (solo || was.map { $0.role != .reviewer && $0.access != .plan } ?? false)
        if existing == nil, !same, builds, stand.access == .plan {
            s.members[i].role = .builder
            s.members[i].access = ceiling
        }
        for k in s.members.indices { s.members[k].seen = min(s.members[k].seen, s.messages.count) }
        s.members[i].seen = min(s.members[i].seen, mine ?? 0)
        s.covering = same
            ? "You were cut off before you finished this. Check what's already done, then do the rest without repeating any of it."
            : "\(lost.agent) was asked to do this and couldn't finish. Take over exactly what \(lost.agent) was asked, with the same instructions and limits. Check what's already done, then do the rest without repeating any of it."
        if !same { s.messages.append(ChatMessage(author: .notice, text: "\(ModelChoice.short(id)) takes over from \(lost.agent)" + (why.map { " · \($0)" } ?? ""))) }

        // A step of the team's plan changes hands, and the plan goes on from there.
        // Only if that step is what failed: a plan you paused stays paused when a question of yours goes wrong.
        let step = s.messages[(mine ?? 0)...].last { $0.pass?.to == lost.speaker }?.pass?.step
        if var p = s.plan, p.phase == .paused, let k = p.steps.firstIndex(where: { $0.state == .todo && $0.owner == was?.id && $0.text == step }) {
            p.steps[k].owner = stand.id
            p.steps[k].takeoverAccess = ceiling.limited(to: p.steps[k].takeoverAccess)
            if kept, p.steps[k].takeoverFrom == nil { p.steps[k].takeoverFrom = failed }
            s.covering = nil
            s.plan = p
            s.waiting = []
            startPlan(s)
            return
        }
        s.takeoverAccess = ceiling
        s.turns = [stand.id] + s.waiting.filter { w in w != stand.id && s.members.contains { $0.id == w } }
        s.waiting = []
        s.liveSteps = []
        nextTurn(s, files: files)
        save(s)
    }

    /// The last reply failed: another model (or the same one) takes it on.
    func askInstead(_ id: String, in s: Session) {
        guard let failed = s.messages.last(where: { $0.author == .claude }), failed.error != nil else { return }
        recover(failed.id, with: id, in: s)
    }

    /// You allowed it in Settings: the next model picks up what one couldn't, and the chat says so.
    func coverIfAllowed(_ id: UUID, in s: Session, byItself: Bool) {
        guard let m = s.messages.first(where: { $0.id == id }), let e = m.error else { return }
        guard !byItself else { return }
        s.covered.insert(m.provider)
        let kind = Trouble.of(e)
        // Work it picked up by itself isn't what you last asked for, so nobody does that again.
        guard !closing, kind.coverable else { return }
        // Noted now: a model asked once leaves as its turn ends.
        let ceiling = s.turnAccess
        var gone = s.synced.first { $0.id == s.speaker }
        gone?.access = ceiling
        let isStep = s.plan?.phase == .running && s.plan?.steps.contains { $0.state == .working && $0.owner == gone?.id } == true
        if isStep, Self.teamCovers, let gone, teammate(for: gone, in: s, waits: true) != nil { return }
        DispatchQueue.main.async { [weak self, weak s] in
            guard let self, let s, self.sessions.contains(where: { $0 === s }), !s.isWorking, !self.closing, s.messages.last(where: { $0.author == .claude })?.id == id,
                  let next = (Self.teamCovers ? gone.flatMap { self.teammate(for: $0, in: s, waits: isStep) }?.model : nil)
                    ?? (Self.coverByItself ? self.standIns(for: m.provider, in: s).first { id in gone?.access == .plan || !s.synced.contains { $0.model == id && $0.access == .plan } } : nil) else { return }
            self.recover(id, with: next, in: s, why: kind.title(m.provider.name), limit: ceiling)
        }
    }

    // MARK: Closed or crashed mid-reply

    func draftFile(_ s: Session) -> URL { dir.deletingLastPathComponent().appendingPathComponent("Drafts/\(s.id.uuidString).json") }

    /// What's come in so far, set aside every few seconds, so a crash loses seconds of a reply and not all of it.
    func keepDrafts() {
        for s in sessions where s.isWorking {
            flushLive(s)
            guard !s.live.isEmpty || !s.liveSteps.isEmpty, s.draftSize != s.live.count + s.liveSteps.count * 7 + s.liveSteps.filter(\.done).count else { continue }
            s.draftSize = s.live.count + s.liveSteps.count * 7 + s.liveSteps.filter(\.done).count
            var m = ChatMessage(author: .claude, text: SharedMemory.hide(s.live), modelName: s.liveModelName ?? ModelChoice.displayName(nil, fallback: s.model),
                                error: Trouble.closedWords, steps: s.liveSteps.isEmpty ? nil : s.liveSteps,
                                speaker: s.members.isEmpty ? nil : s.model, role: s.current.map { $0.once ? "Asked once" : $0.role.name })
            m.linked = s.linkedAsk == nil ? nil : true
            m.retryAccess = s.turnAccess
            m.tokens = s.turnTokens
            m.receipt = s.meter?.receipt
            m.after = s.lastNonAdvisory?.id
            Store.shared.save(m, to: draftFile(s), backup: false)
        }
    }

    /// On opening: a reply that was under way when Meldryn went away is shown as far as it got, ready to carry on.
    func pickUpUnfinished() {
        for s in sessions {
            defer { s.interruptedAccess = nil; s.members.filter(\.once).forEach { guestLeaves($0.id, in: s) } }
            let file = draftFile(s)
            let draft = Store.shared.read(ChatMessage.self, from: file)
            let last = s.lastNonAdvisory
            let cut = s.speaker != nil && s.waiting.first == s.speaker && last?.error == nil
            if cut { s.waiting.removeFirst() }
            if let draft {
                Store.shared.remove(file)
                // An old draft could be anchored to a plan warning. Never restore
                // it across a later user message or a completed reply.
                if draft.after == last?.id || s.messages.reversed().prefix(while: { $0.isUsageNotice }).contains(where: { $0.id == draft.after }) {
                    s.messages.append(draft)
                    save(s)
                }
                continue
            }
            // Older continuations stored their unsent summary as the first user message.
            if s.chatState.continuedFrom != nil, s.chatState.handoff == nil, s.messages.count == 1,
               !cut, s.interruptedAccess == nil { continue }
            let interruptedStart = s.chatState.handoff != nil && last == nil && s.interruptedAccess != nil
            guard cut || interruptedStart || last?.author == .you,
                  last?.checkIn == nil, s.members.isEmpty || s.speaker != nil else { continue }
            s.messages.append(ChatMessage(author: .claude, text: "", modelName: ModelChoice.displayName(nil, fallback: s.model), error: Trouble.closedWords,
                                          speaker: s.members.isEmpty ? nil : s.model, role: s.current.map { $0.role.name },
                                          linked: s.messages.last(where: { $0.author == .you })?.linked, retryAccess: s.interruptedAccess))
            save(s)
        }
    }
}

/// In place of a reply that didn't come: what happened, in plain words, and what you can do now.
struct TroubleCard: View {
    @Environment(AppModel.self) private var model
    @AppStorage("settingsTab") private var settingsTab = "accounts"
    let message: ChatMessage
    let latest: Bool
    let retry: () -> Void

    var body: some View {
        let words = message.error ?? "", kind = Trouble.of(words)
        let who = kind == .model || kind == .long ? message.agent : message.provider.name
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: kind == .closed ? "pause.circle" : kind == .network ? "wifi.slash" : "exclamationmark.triangle").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(kind == .closed ? Palette.text2 : Palette.amber).frame(width: 16, height: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.title(who)).font(Fonts.panel.weight(.medium)).foregroundStyle(Palette.text)
                    Text(kind.advice).font(Fonts.small).foregroundStyle(Palette.text2)
                    if kind != .closed, kind != .crashed {
                        Text("It said: \(words)").font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(4).textSelection(.enabled).padding(.top, 2)
                    }
                }
            }
            if latest, kind != .closed, let s = model.selected {
                HStack(spacing: 8) {
                    if kind == .signIn || kind == .missing { SecondaryButton(label: "Open Settings") { settingsTab = "accounts"; AppModel.shared.openSettings() } }
                    SecondaryButton(label: "Try again") {
                        if s.chatState.handoff != nil && !s.messages.contains(where: { $0.author == .you }) { retry() }
                        else if !s.members.isEmpty, let sp = message.speaker { model.recover(message.id, with: sp, in: s) }
                        else if message.text.isEmpty && (message.steps ?? []).isEmpty { retry() }
                        else { model.send("Carry on from where you stopped. Check what’s already done first, so nothing is done twice.", in: s) }
                    }
                    if kind.othersCan { ForEach(model.standIns(for: message.provider, in: s), id: \.self) { id in
                        SecondaryButton(label: "Ask \(ModelChoice.short(id)) instead") { model.recover(message.id, with: id, in: s) }
                    } }
                }
                .padding(.leading, 24)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border))
    }
}
