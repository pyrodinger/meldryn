import SwiftUI

// Parallel work: while one member speaks in the chat, plan steps that don't wait for it run on their own
// engines beside it. Only one model changes files at a time; models that only read (Reviewers) run
// alongside anyone. A side run's reply lands in the chat, folded, when it's done.

@Observable final class SideRun: Identifiable {
    let id = UUID()
    let step: UUID
    let member: UUID
    let model: String
    let started = Date()
    var text = ""
    var steps: [Step] = []
    var activity = "Starting"
    var approvals: [Approval] = []
    var questions: [Question] = []
    var tokens: TokenUse?
    var meter = Meter(ready: false)
    var stopped = false
    @ObservationIgnored var engine: (any ModelEngine)?
    @ObservationIgnored var seenAt = 0
    @ObservationIgnored var finished = false
    @ObservationIgnored var afterStep = false

    init(step: UUID, member: UUID, model: String) { self.step = step; self.member = member; self.model = model }
}

extension AppModel {
    static let maxAtOnce = 3

    /// Starts every step that's ready and allowed to run now: the first in the chat if nobody is speaking,
    /// the rest beside it. Finishes the plan when every step is done.
    func runNextStep(_ s: Session) {
        guard !closing, !s.deleted, s.plan?.phase == .running else { return }
        if s.plan!.steps.allSatisfy({ $0.state == .done }) {
            if s.sideRuns.isEmpty { finishPlan(s); handBack(s) }
            return
        }
        let members = s.synced
        guard let lead = members.first(where: { $0.role == .lead }) ?? members.first else { return }
        for i in s.plan!.steps.indices where s.plan!.ready(i) {
            let p = s.plan!
            guard p.phase == .running, p.working < Self.maxAtOnce else { break }
            var owner = members.first { $0.id == p.steps[i].owner } ?? lead
            owner.access = owner.access.limited(to: p.steps[i].takeoverAccess)
            let busy = (s.isWorking && s.speaker == owner.id) || p.steps.contains { $0.state == .working && $0.owner == owner.id }
            if busy || s.turns.contains(owner.id) { continue }
            if s.isWorking, s.aside.contains(where: { $0.from === s.engines[owner.id] }) { continue }
            // One model changes files at a time.
            if owner.access != .plan, (s.isWorking && s.turnAccess != .plan) || s.sideRuns.contains(where: { $0.engine?.access != .plan }) { continue }
            let inChat = !s.isWorking && s.turns.isEmpty
            var q = p
            q.steps[i].owner = owner.id; q.steps[i].state = .working; q.steps[i].started = Date()
            s.plan = q
            passLine(i, to: owner, in: s)
            if inChat {
                s.hops = 0
                s.turns = [owner.id]
                nextTurn(s)
            } else {
                startSide(q.steps[i], owner: owner, in: s)
            }
        }
        save(s)
    }

    /// "Claude handed GPT 'Write tests'", or "Claude started …" for its own step.
    private func passLine(_ i: Int, to owner: Member, in s: Session) {
        guard let p = s.plan else { return }
        let lead = s.members.first { $0.role == .lead } ?? s.members[0]
        let before = p.needs(i).last.flatMap { p.steps.indices.contains($0) ? member(p.steps[$0].owner, in: s) : nil } ?? lead
        let who = before.id == owner.id ? "\(MemberChips.label(owner, in: s)) started"
            : "\(MemberChips.label(before, in: s)) handed \(MemberChips.label(owner, in: s))"
        var line = ChatMessage(author: .notice, text: "\(who) “\(p.steps[i].text)”")
        line.pass = PlanPass(from: before.model, to: owner.model, step: p.steps[i].text, stepID: p.steps[i].id)
        s.messages.append(line)
    }

    /// A step on its own engine, beside whoever is speaking. It picks up the member's own thread.
    private func startSide(_ step: TeamPlan.Step, owner m: Member, in s: Session) {
        let run = SideRun(step: step.id, member: m.id, model: m.model)
        run.meter.receipt.provider = m.provider.rawValue
        // Its idle engine has the thread open: close it, so only this one uses it.
        s.engines[m.id]?.shutdown(); s.engines[m.id] = nil
        let epoch = usageEpoch[m.provider, default: 0]
        let report: ([EngineEvent]) -> Void = { [weak self, weak s, weak run] events in
            guard let self, let s, !s.deleted else { return }
            for event in events where !self.correctedUsage(event, in: s) {
                guard let run, !run.finished else { continue }
                if event.isPlanReading, self.usageEpoch[m.provider, default: 0] != epoch { continue }
                self.sideEvents([event], run: run, in: s)
            }
        }
        let e: any ProviderEngine = switch m.provider {
        case .openai: CodexEngine(sessionId: m.nativeId, model: m.model, effort: m.effort, folder: s.folder, onEvents: report)
        case .grok: GrokEngine(sessionId: m.nativeId, model: m.model, effort: m.effort, folder: s.folder, onEvents: report)
        case .claude: ClaudeEngine(sessionId: m.nativeId, model: m.model, effort: m.effort, folder: s.folder, onEvents: report)
        }
        e.chatId = UUID()
        (e as? ClaudeEngine)?.tools = s.tools
        e.access = m.role == .reviewer ? .plan : m.access
        e.readOnly = e.access == .plan
        run.engine = e
        run.seenAt = s.messages.count
        s.sideRuns.append(run)
        if step.takeoverFrom == nil { Telemetry.record(.parallelStepStarted, providers: s.members.map(\.provider)) }
        do {
            let prompt = teamPrompt(for: m, in: s, meter: run.meter, caller: e, side: true)
            let message = Self.withContinuation(prompt, for: m, in: s)
            run.meter.receipt.handoffBytes = (run.meter.receipt.handoffBytes ?? 0) + message.utf8.count - prompt.utf8.count
            e.recap = Self.teamRecovery(for: m, in: s, meter: run.meter)
            run.meter.receipt.retry = step.takeoverFrom != nil
            run.meter.dispatch = Date()
            run.meter.handoffPrep = Date().timeIntervalSince(run.meter.start)
            try e.send(message, attachments: [])
            run.meter.handed = Date()
        }
        catch { endSide(run, in: s, error: error.localizedDescription) }
    }

    func sideEvents(_ events: [EngineEvent], run: SideRun, in s: Session) {
        run.meter.saw(events)
        for ev in events {
            switch ev {
            case .usage: _ = noteTool(ev, for: Provider.of(run.model))
            case let .usageNotice(notice): showUsageNotice(notice, in: s)
            case let .started(id, _):
                run.engine?.sessionId = id
            case .lostThread:
                run.meter.evidence.invalidate()
                if let i = s.members.firstIndex(where: { $0.id == run.member }) {
                    s.members[i].nativeId = nil
                    s.members[i].forgetDelivery()
                }
            case .notice(_, _, "compact"):
                run.meter.compacted = true
                run.meter.evidence.invalidate()
                run.engine?.contextBriefing?.compacted(run.engine?.sessionId, rewrites: run.engine?.keepsNoteWhenCompacting == true)
                if let i = s.members.firstIndex(where: { $0.id == run.member }) { s.members[i].forgetDelivery() }
            case let .activity(a): run.activity = a
            case .textBlock:
                if !run.text.isEmpty, !run.text.hasSuffix("\n\n") { run.text += "\n\n" }
            case let .text(t):
                if run.afterStep, !run.text.isEmpty, !run.text.hasSuffix("\n") { run.text += "\n\n" }
                run.afterStep = false
                run.text += t
            case let .dropText(t):
                if run.text.hasSuffix(t) { run.text.removeLast(t.count) }
            case let .step(st):
                if let i = run.steps.firstIndex(where: { $0.id == st.id }) {
                    let old = run.steps[i]; run.steps[i] = st
                    run.steps[i].output = old.output; run.steps[i].done = old.done; run.steps[i].failed = old.failed
                } else {
                    var st = st; st.at = run.text.count; run.steps.append(st)
                }
                run.activity = st.title; run.afterStep = true
            case let .stepResult(id, output, failed, _):
                if let i = run.steps.firstIndex(where: { $0.id == id }) {
                    run.steps[i].done = true; run.steps[i].failed = failed; run.steps[i].output = output.isEmpty ? nil : output
                }
            case let .approval(a):
                if run.engine?.access == .plan { run.engine?.answer(a, allow: false) }
                else { run.approvals.append(a); waiting(s, "\(ModelChoice.short(run.model)) needs your OK", "It wants to \(a.plain)") }
            case let .approvalCancelled(id): run.approvals.removeAll { $0.id == id }
            case let .question(q): run.questions.append(q); waiting(s, "\(ModelChoice.short(run.model)) has a question for you", q.items.first?.question ?? "")
            case let .plan(p):
                // Grok sends rejection notes as separate model prompts. Decline
                // this automatic request inline and let the assigned step finish.
                let note = run.engine is GrokEngine ? nil : "This step doesn't change files. Report what you found instead."
                run.engine?.answer(p, approve: false, then: nil, note: note)
            case let .turnTokens(t): run.tokens = run.tokens.map { $0 + t } ?? t
            case let .turnDone(error): endSide(run, in: s, error: run.stopped ? nil : error)
            case .exited: endSide(run, in: s, error: run.stopped ? nil : "\(ModelChoice.short(run.model)) stopped before it finished.")
            default: break
            }
        }
    }

    func answerSide(_ a: Approval, run: SideRun, allow: Bool, forSession: Bool = false, in s: Session) {
        guard !run.finished, run.approvals.contains(a) else { return }
        run.approvals.removeAll { $0.id == a.id }
        run.engine?.answer(a, allow: allow && run.engine?.access != .plan)
    }

    func answerSide(_ q: Question, run: SideRun, answers: [String: String]) {
        run.questions.removeAll { $0.id == q.id }
        run.engine?.answer(q, answers: answers)
    }

    func stopSide(_ run: SideRun, in s: Session) {
        run.stopped = true
        run.engine?.stop()
        later(3) { [weak self, weak s, weak run] in   // a tool that doesn't answer a stop
            guard let self, let s, let run, !run.finished else { return }
            self.endSide(run, in: s, error: nil)
        }
    }

    func coverStep(_ k: Int, in p: inout TeamPlan, chat s: Session, reply: ChatMessage?) -> Bool {
        guard let error = reply?.error, var gone = s.synced.first(where: { $0.id == p.steps[k].owner }) else { return false }
        s.covered.insert(gone.provider)
        let kind = Trouble.of(error)
        guard Self.teamCovers, !closing, p.phase == .running, kind.coverable else { return false }
        gone.access = gone.access.limited(to: p.steps[k].takeoverAccess)
        guard let next = teammate(for: gone, in: s, waits: true) else { return false }
        p.steps[k].takeoverAccess = gone.access
        if p.steps[k].takeoverFrom == nil { p.steps[k].takeoverFrom = reply?.id }
        // This member may already have been assigned a failed teammate's step while it was busy.
        for j in p.steps.indices where p.steps[j].owner == gone.id && p.steps[j].state == .todo && p.steps[j].takeoverAccess != nil {
            p.steps[j].owner = next.id
        }
        s.messages.append(ChatMessage(author: .notice, text: "\(next.name) takes over from \(gone.name) · \(kind.title(gone.provider.name))"))
        return true
    }

    /// A side run ended: its reply joins the chat folded, the step is done (or back to do), the plan goes on.
    func endSide(_ run: SideRun, in s: Session, error: String?) {
        guard !run.finished else { return }
        run.finished = true
        let effort = run.engine?.effort ?? member(run.member, in: s)?.effort
        func account(_ msg: inout ChatMessage) {
            msg.tokens = run.tokens
            msg.receipt = run.meter.receipt
            let outcome = run.stopped ? "stopped" : error.map { "\(Trouble.of($0))" } ?? "done"
            Readings.add(run.meter.reading(s, msg, outcome: outcome,
                                           model: run.model, effort: effort))
        }
        if error != nil || run.stopped { run.engine?.contextBriefing?.invalidate() }
        else { run.engine?.contextBriefing?.confirm() }
        let sid = run.engine?.sessionId
        let access = run.engine?.access
        run.engine?.shutdown(); run.engine = nil
        s.sideRuns.removeAll { $0.id == run.id }
        defer {
            if !closing, !s.isWorking, !s.turns.isEmpty {
                nextTurn(s, files: s.waitingFiles)
                save(s)
            }
        }
        guard var p = s.plan, let k = p.steps.firstIndex(where: { $0.id == run.step }) else {
            // The plan was replaced while this step was stopping. What it used still counts.
            var msg = ChatMessage(author: .claude, text: "", modelName: ModelChoice.displayName(nil, fallback: run.model),
                                  stopped: run.stopped, speaker: run.model)
            account(&msg)
            s.retainUsage(msg)
            save(s)
            return
        }
        let m = member(run.member, in: s)
        if let i = s.members.firstIndex(where: { $0.id == run.member }) {
            if let sid { s.members[i].nativeId = sid }
            if error == nil, !run.stopped, sid != nil { s.members[i].acknowledge(run.seenAt, in: s, meter: run.meter) }
        }
        let (text, block) = TeamPlan.takeSummary(run.text.trimmingCharacters(in: .whitespacesAndNewlines))
        if run.stopped || error != nil {
            p.steps[k].state = .todo; p.steps[k].started = nil
            var partial: ChatMessage?
            if !text.isEmpty || !run.steps.isEmpty || error != nil || run.stopped {
                var msg = ChatMessage(author: .claude, text: text, modelName: ModelChoice.displayName(nil, fallback: run.model),
                                      stopped: run.stopped, error: error, steps: run.steps.isEmpty ? nil : run.steps,
                                      speaker: run.model, role: m?.role.name)
                msg.retryAccess = access ?? p.steps[k].takeoverAccess
                account(&msg)
                s.messages.append(msg)
                noteLimit(msg.id, in: s)
                partial = msg
            }
            if p.phase == .running {
                if !coverStep(k, in: &p, chat: s, reply: partial) { p.phase = .paused }
                else { later(0) { [weak self, weak s] in if let self, let s { self.runNextStep(s) } } }
            }
            s.plan = p
            save(s)
            return
        }
        var msg = ChatMessage(author: .claude, text: text, modelName: ModelChoice.displayName(nil, fallback: run.model),
                              steps: run.steps.isEmpty ? nil : run.steps, speaker: run.model, role: m?.role.name)
        account(&msg)
        msg.step = run.step
        s.messages.append(msg)
        let (done, decided) = block.map(TeamPlan.summary) ?? (nil, [])
        p.steps[k].done = done ?? TeamPlan.outcome(text)
        p.steps[k].decided = decided.isEmpty ? nil : decided
        p.steps[k].state = .done
        p.steps[k].ended = Date()
        s.plan = p
        if selectedId != s.id || !NSApp.isActive { s.unread = selectedId != s.id }
        save(s)
        runNextStep(s)
    }
}

// MARK: In the chat

/// A step running beside the chat: who, which step, what it's doing, how long; its questions and approvals.
struct SideRunCard: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let run: SideRun

    var body: some View {
        let step = session.plan?.steps.first { $0.id == run.step }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Spinner(size: 12).frame(width: 12, height: 12)
                Avatar(provider: Provider.of(run.model), size: 18)
                Text(ModelChoice.short(run.model)).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                Text(step?.text ?? "").font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
                Spacer(minLength: 8)
                Text(run.started, style: .timer).font(Fonts.small).foregroundStyle(Palette.text3).monospacedDigit()
                Button { model.stopSide(run, in: session) } label: {
                    Image(systemName: "stop.fill").font(.system(size: 9)).foregroundStyle(Palette.text2).frame(width: 20, height: 20)
                }
                .buttonStyle(.plain).help("Stop this step")
            }
            let reads = run.steps.filter { $0.kind == .read }.count
            Text(run.activity + (reads > 1 ? " · \(reads) files read" : "")).font(Fonts.small).foregroundStyle(Palette.text3).lineLimit(1)
            ForEach(run.approvals) { a in
                HStack(spacing: 8) {
                    Circle().fill(Palette.amber).frame(width: 6, height: 6)
                    Text("\(ModelChoice.short(run.model)) needs your OK to \(a.plain): \(a.summary.components(separatedBy: "\n").first ?? "")")
                        .font(Fonts.small).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    small("Deny") { model.answerSide(a, run: run, allow: false, in: session) }
                    small("Allow", primary: true) { model.answerSide(a, run: run, allow: true, in: session) }
                }
            }
            ForEach(run.questions) { q in
                ForEach(q.items, id: \.question) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Circle().fill(Palette.amber).frame(width: 6, height: 6)
                            Text(item.question).font(Fonts.panel).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(spacing: 8) {
                            ForEach(item.options.map(\.label), id: \.self) { label in
                                small(label) { model.answerSide(q, run: run, answers: [item.question: label]) }
                            }
                        }
                        .padding(.leading, 12)
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(run.approvals.isEmpty && run.questions.isEmpty ? Palette.border : Palette.amber.opacity(0.4)))
    }

    private func small(_ label: String, primary: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(Fonts.smallStrong).foregroundStyle(primary ? .white : Palette.text)
                .padding(.horizontal, 10).frame(height: 24)
                .background(primary ? Palette.accent : Palette.surface2, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }
}
