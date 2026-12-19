import SwiftUI

// The team's plan: the Lead turns your goal into steps, each owned by one member. Nothing runs until
// you press Start; then each step goes to its owner in turn, and the team reports back to you in one card
// when it needs you and when it's done. The reports are built from each step's own summary: no extra
// model calls.

struct TeamPlan: Codable, Equatable {
    struct Step: Codable, Equatable, Identifiable {
        enum State: String, Codable { case todo, working, done }
        var id = UUID()
        var text: String
        var owner: UUID              // a member
        var state: State = .todo
        var started: Date? = nil
        var ended: Date? = nil
        var done: String? = nil      // what the owner said it did
        var decided: [String]? = nil
        var takeoverAccess: Access?
        var takeoverFrom: UUID?
        var needs: [Int]? = nil      // steps (by index) it waits for; nil = every step before it
    }
    enum Phase: String, Codable { case proposed, running, paused, finished, dropped }
    var goal: String
    var steps: [Step]
    var phase: Phase = .proposed
    var proposedIn: UUID? = nil      // the Lead's message with the plan
    var started: Date? = nil
    var reported = 0                 // finished steps already in a report
    var doneCount: Int { steps.filter { $0.state == .done }.count }
    var live: Bool { phase == .running || phase == .paused }
    var working: Int { steps.filter { $0.state == .working }.count }

    /// The steps a step waits for: what it says, else every step before it.
    func needs(_ i: Int) -> [Int] { steps[i].needs ?? Array(0..<i) }
    /// Ready: not started, and everything it waits for is done.
    func ready(_ i: Int) -> Bool { steps[i].state == .todo && needs(i).allSatisfy { steps.indices.contains($0) ? steps[$0].state == .done : true } }
    /// "At once" (starts with the step above) or "After 1, 3", for steps that don't simply follow the one before.
    func tag(_ i: Int) -> String? {
        guard i > 0 else { return nil }
        let n = needs(i)
        if n == Array(0..<i) { return nil }
        if n == needs(i - 1) { return "At once" }
        return n.isEmpty ? "At once" : "After " + n.map { String($0 + 1) }.joined(separator: ", ")
    }
}

/// "Claude handed GPT 'Write tests'": a step starting.
struct PlanPass: Codable, Equatable {
    var from: String
    var to: String
    var step: String
    var stepID: UUID? = nil
}

/// One card from the team: what was done, what was decided, and what needs you.
struct TeamReport: Codable, Equatable {
    struct Line: Codable, Equatable, Hashable {
        var model: String
        var text: String
        var stepID: UUID? = nil
    }
    var final: Bool
    var done: [Line]
    var decided: [Line]
    var asks: [Line] = []
    var minutes: Int
    var stepsDone: Int
    var stepsTotal: Int
    var stepIDs: [UUID]? = nil
}

extension TeamPlan {
    /// A fenced block in a reply: the reply without it, and what was inside.
    static func take(_ name: String, from text: String) -> (String, String?) {
        let pattern = "```" + name + #"[ \t]*\n([\s\S]*?)```"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let all = Range(m.range, in: text), let body = Range(m.range(at: 1), in: text) else { return (text, nil) }
        var rest = text; rest.removeSubrange(all)
        return (rest.trimmingCharacters(in: .whitespacesAndNewlines), String(text[body]))
    }

    /// "- GPT: Write tests" lines → steps, owners matched to the members by any name they go by.
    static func parse(_ block: String, members: [Member], in s: Session, lead: UUID) -> [Step] {
        block.split(separator: "\n").compactMap { raw -> Step? in
            var line = raw.trimmingCharacters(in: .whitespaces)
            if let r = line.range(of: #"^(?:[-*•]|\d+[.)])\s*"#, options: .regularExpression) { line.removeSubrange(r) }
            guard !line.isEmpty else { return nil }
            var owner = lead, text = line
            if let colon = line.firstIndex(of: ":") {
                let who = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "@", with: "")
                if let m = members.first(where: { m in
                    m.tags
                        .contains { $0.lowercased() == who }
                }) {
                    owner = m.id
                    text = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
            }
            // "(at once)" starts with the step above; "(after 1, 3)" waits for those.
            var needs: [Int]? = nil
            if let r = text.range(of: #"\s*\((?:at once|alongside|in parallel)\)\s*$"#, options: [.regularExpression, .caseInsensitive]) {
                text.removeSubrange(r); needs = [-1]
            } else if let r = text.range(of: #"\s*\(after\s+([\d,\s]+)\)\s*$"#, options: [.regularExpression, .caseInsensitive]) {
                needs = text[r].components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }.map { $0 - 1 }
                text.removeSubrange(r)
            }
            return text.isEmpty ? nil : Step(text: text, owner: owner, needs: needs)
        }
        .reduce(into: [Step]()) { (out: inout [Step], st: Step) in
            // "At once" waits for whatever the step above waits for.
            var st = st
            if st.needs == [-1] {
                let i = out.count
                st.needs = i == 0 ? [] : (out[i - 1].needs ?? Array(0..<(i - 1)))
            }
            out.append(st)
        }
    }

    /// The summary block, or the same lines when a model left the fence off ("step" then "done: …").
    static func takeSummary(_ text: String) -> (String, String?) {
        let (rest, block) = take("step", from: text)
        if block != nil { return (rest, block) }
        var paras = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n\n")
        guard let last = paras.last else { return (text, nil) }
        let lines = last.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let body = lines.first?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "`:")) == "step" ? Array(lines.dropFirst()) : lines
        guard body.first?.lowercased().hasPrefix("done:") == true else { return (text, nil) }
        paras.removeLast()
        return (paras.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines), body.joined(separator: "\n"))
    }

    /// While a reply streams: its plan or step block stays out of sight, finished, open or half-typed.
    static func hide(_ text: String, inStep: Bool = false) -> String {
        var t = text
        for name in ["plan", "step"] {
            while case let (rest, block) = take(name, from: t), block != nil { t = rest }
            if let r = t.range(of: "(?m)^[ \\t]*```" + name + "[ \\t]*(?:\\n|\\z)", options: .regularExpression) { t = String(t[..<r.lowerBound]) }
        }
        // The fence left off: "step" then "done: …" as the last paragraph.
        if inStep, let r = t.range(of: #"(?:\A|\n\n)(?:step:?[ \t]*\n)?done:(?:(?!\n\n)[\s\S])*\z"#, options: [.regularExpression, .caseInsensitive]) { t = String(t[..<r.lowerBound]) }
        // The fence still being typed, when it isn't closing another block.
        let start = t.lastIndex(of: "\n").map { t.index(after: $0) } ?? t.startIndex
        let last = t[start...], before = t[..<start]
        if last.hasPrefix("`"), ["```plan", "```step"].contains(where: { $0.hasPrefix(last) }),
           before.components(separatedBy: "```").count % 2 == 1 { t = String(before) }
        return t
    }

    /// The step summary at the end of a reply: "done: …" and any "decided: …" lines.
    static func summary(_ block: String) -> (String?, [String]) {
        var done: String?, decided: [String] = []
        for raw in block.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.lowercased().hasPrefix("done:") { done = line.dropFirst(5).trimmingCharacters(in: .whitespaces) }
            if line.lowercased().hasPrefix("decided:") {
                let d = line.dropFirst(8).trimmingCharacters(in: .whitespaces)
                if !d.isEmpty, d.lowercased() != "none" { decided.append(d) }
            }
        }
        return (done, decided)
    }

    /// For a step that didn't sum itself up: the start of its last paragraph, where models say what they did
    /// (the first one is usually what they're about to do).
    static func outcome(_ text: String) -> String {
        let paras = text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") && !$0.hasPrefix("|") }
        return firstSentence(paras.last ?? text)
    }

    /// The first sentence of a reply.
    static func firstSentence(_ text: String) -> String {
        Sentences.fit(Sentences.split(text.replacingOccurrences(of: "\n", with: " ")).first?.trimmingCharacters(in: .whitespaces) ?? "", 160)
    }
}

extension AppModel {
    func member(_ id: UUID, in s: Session) -> Member? { s.members.first { $0.id == id } }

    /// What the Lead is told about plans, on a turn where it could propose one.
    func planInstructions(for m: Member, in s: Session) -> String? {
        // A paused plan doesn't stand in the way: you've moved on, and a new plan takes its place.
        guard m.role == .lead, !m.once, s.members.filter({ !$0.once }).count > 1, s.plan?.phase != .running else { return nil }
        let names = s.members.filter { !$0.once }.map { MemberChips.label($0, in: s) }.joined(separator: ", ")
        return """

        Answer small tasks and questions directly. For multi-step or shared work, propose a plan and wait for the user to start it unless told to proceed without stopping. Briefly explain, then end with:
        ```plan
        - \(MemberChips.label(m, in: s)): a step
        - Name: start alongside step above (at once)
        - Name: needs only step 1 (after 1)
        ```
        2 to 6 sequential steps, one per line. Owners: \(names). Use parallel markers only for independent work. One writer at a time. Reviewers only read and check. Assign yourself final review and summary.
        """
    }

    /// What the owner of a running step is told instead of the usual turn instructions.
    func stepInstructions(for m: Member, in s: Session) -> String? {
        guard let p = s.plan, p.phase == .running, let i = p.steps.firstIndex(where: { $0.state == .working && $0.owner == m.id }) else { return nil }
        let before = p.steps[..<i].filter { $0.state == .done }.map { st in
            "- \(member(st.owner, in: s).map { MemberChips.label($0, in: s) } ?? "Someone"): \(st.text)" + (st.done.map { " → \($0)" } ?? "")
        }
        let after = p.steps[(i + 1)...].map { st in "- \(member(st.owner, in: s).map { MemberChips.label($0, in: s) } ?? "Someone"): \(st.text)" }
        return """
        Plan \(i + 1)/\(p.steps.count): \(p.goal)
        Your step: \(p.steps[i].text)
        \(before.isEmpty ? "" : "Done:\n" + before.joined(separator: "\n") + "\n")\(after.isEmpty ? "" : "Next:\n" + after.joined(separator: "\n") + "\n")
        Do only your step. Use the question tool for user decisions. End with:
        ```step
        done: one-sentence outcome
        decided: key decision (optional, one per line)
        ```
        """
    }

    /// After the Lead's reply: a plan in it becomes the proposed plan, and the block leaves the text.
    func takePlan(from i: Int, in s: Session, lead: Member) {
        guard s.messages.indices.contains(i) else { return }
        let (text, block) = TeamPlan.take("plan", from: s.messages[i].text)
        guard let block else { return }
        let steps = TeamPlan.parse(block, members: s.members.filter { !$0.once }, in: s, lead: lead.id)
        // Not one to start (another is running, or it's a single step): shown as a plain list, never as code.
        guard steps.count >= 2, s.plan?.phase != .running else {
            s.messages[i].text = [text, block.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty }.joined(separator: "\n\n")
            return
        }
        let goal = s.messages[..<i].last { $0.author == .you }?.text
            ?? ContinuationBrief.read(s)?.goal ?? "the user's request"
        s.messages[i].text = text
        s.messages[i].planned = true
        s.plan = TeamPlan(goal: TeamPlan.firstSentence(goal), steps: steps, proposedIn: s.messages[i].id)
    }

    func editPlan(_ s: Session, _ change: (inout TeamPlan) -> Void) {
        guard var p = s.plan else { return }
        change(&p); s.plan = p; save(s)
    }

    func startPlan(_ s: Session) {
        guard s.plan?.phase == .proposed || s.plan?.phase == .paused, !s.isWorking else { return }
        if s.plan?.started == nil { Telemetry.record(.planStarted, providers: s.members.map(\.provider)) }
        editPlan(s) { p in p.phase = .running; if p.started == nil { p.started = Date() } }
        runNextStep(s)
    }

    func pausePlan(_ s: Session) {
        editPlan(s) { $0.phase = .paused }
        if s.isWorking { stop(s) }
        for r in s.sideRuns { stopSide(r, in: s) }
    }

    func dropPlan(_ s: Session) {
        editPlan(s) { $0.phase = .dropped }
        if s.isWorking { stop(s) }
        for r in s.sideRuns { stopSide(r, in: s) }
    }

    /// The owner of a step finished its turn: keep its summary, fold its reply, and go on.
    /// Returns true when this turn was a plan step, so the usual hand-offs don't apply.
    func stepEnded(_ s: Session, speaker id: UUID, stopped: Bool, failed: Bool) -> Bool {
        // A step running beside the chat ends there. Pause comes first, then the stop, so a paused plan counts too.
        guard var p = s.plan, p.phase == .running || p.phase == .paused,
              let k = p.steps.firstIndex(where: { st in st.state == .working && st.owner == id && !s.sideRuns.contains { $0.step == st.id } }) else { return false }
        if stopped || failed {
            p.steps[k].state = .todo; p.steps[k].started = nil
            if stopped || !failed || !coverStep(k, in: &p, chat: s, reply: s.messages.last) { p.phase = .paused }
            s.plan = p
            return true
        }
        if let i = s.messages.lastIndex(where: { $0.author == .claude }), s.messages[i].speaker == member(id, in: s)?.model {
            let (text, block) = TeamPlan.takeSummary(s.messages[i].text)
            let (done, decided) = block.map(TeamPlan.summary) ?? (nil, [])
            s.messages[i].text = text
            s.messages[i].step = p.steps[k].id
            p.steps[k].done = done ?? TeamPlan.outcome(text)
            p.steps[k].decided = decided.isEmpty ? nil : decided
        }
        p.steps[k].state = .done
        p.steps[k].ended = Date()
        s.plan = p
        later(0) { [weak self, weak s] in if let self, let s { self.runNextStep(s) } }
        return true
    }

    /// A question came up mid-plan: the team reports what's been done since you last heard, and what it needs.
    func reportForQuestion(_ q: Question, in s: Session) {
        guard var p = s.plan, p.phase == .running else { return }
        let fresh = p.steps.filter { $0.state == .done }.dropFirst(p.reported)
        guard !fresh.isEmpty else { return }
        let asks = q.items.map { TeamReport.Line(model: s.model, text: $0.question) }
        s.messages.append(report(p, steps: Array(fresh), final: false, asks: asks, in: s))
        p.reported = p.doneCount
        s.plan = p
    }

    func finishPlan(_ s: Session) {
        guard var p = s.plan else { return }
        p.phase = .finished
        s.messages.append(report(p, steps: p.steps, final: true, asks: [], in: s))
        Telemetry.record(.planCompleted, providers: s.members.map(\.provider))
        p.reported = p.doneCount
        s.plan = p
        save(s)
        if selectedId != s.id || !NSApp.isActive {
            notify(title: "Meldryn", body: "Your team report is ready.", session: s.id, message: s.messages.last?.id, kind: .completion)
        }
    }

    private func report(_ p: TeamPlan, steps: [TeamPlan.Step], final: Bool, asks: [TeamReport.Line], in s: Session) -> ChatMessage {
        let model = { (st: TeamPlan.Step) in self.member(st.owner, in: s)?.model ?? s.model }
        let done = steps.compactMap { st in st.done.map { TeamReport.Line(model: model(st), text: $0, stepID: st.id) } }
        let decided = steps.flatMap { st in (st.decided ?? []).map { TeamReport.Line(model: model(st), text: $0, stepID: st.id) } }
        let since = final ? p.started : (s.messages.last { $0.report != nil }?.date ?? p.started)
        let minutes = max(1, Int(Date().timeIntervalSince(since ?? Date()) / 60))
        var m = ChatMessage(author: .notice, text: final ? "The team finished" : "Update from the team")
        m.report = TeamReport(final: final, done: done, decided: decided, asks: asks, minutes: minutes, stepsDone: p.doneCount, stepsTotal: p.steps.count, stepIDs: steps.map(\.id))
        return m
    }
}

// MARK: The plan, pinned over the chat

struct PlanPin: View {
    @Environment(AppModel.self) private var model
    let session: Session
    /// One line while the team works; click to see the steps.
    @StateObject private var open = Box(false)

    var body: some View {
        if let p = session.plan, p.live {
            VStack(alignment: .leading, spacing: 4) {
                Button { withAnimation(Motion.reduced ? nil : .easeOut(duration: 0.15)) { open.value.toggle() } } label: {
                    HStack(spacing: 8) {
                        Circle().stroke(Palette.surface2, lineWidth: 2)
                            .overlay(Circle().trim(from: 0, to: p.steps.isEmpty ? 0 : CGFloat(p.doneCount) / CGFloat(p.steps.count))
                                .stroke(Palette.accent, style: .init(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90)))
                            .frame(width: 11, height: 11)
                        Text("Plan").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                        Text("\(p.doneCount) of \(p.steps.count)").font(Fonts.small).foregroundStyle(Palette.text3).monospacedDigit()
                        Text(p.steps.first { $0.state == .working }.map { "Now: " + $0.text } ?? p.goal).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
                        Spacer(minLength: 8)
                        status(p)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.text3)
                            .rotationEffect(.degrees(open.value ? 0 : -90))
                    }
                    .frame(height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if open.value {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(p.steps) { st in
                                PlanStepRow(session: session, step: st, live: true) { open.value = false }
                            }
                        }.animation(Motion.settle, value: p.steps.map(\.state))
                    }
                    .frame(height: min(174, CGFloat(p.steps.count * 34)))
                    .scrollBounceBehavior(.basedOnSize)
                    HStack(spacing: 12) {
                        Spacer()
                        if p.phase == .paused {
                            Button("Drop plan") { model.dropPlan(session) }.buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                            Button("Resume") { model.startPlan(session) }.buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.accent)
                                .disabled(session.isWorking)
                        } else {
                            Button("Pause") { model.pausePlan(session) }.buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                                .help("Stop after this, and keep the plan to resume")
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(Palette.bg)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.border).frame(height: 1) }
            .transition(.opacity)
        }
    }

    @ViewBuilder private func status(_ p: TeamPlan) -> some View {
        let working = p.steps.first { $0.state == .working }
        if p.phase == .paused {
            Text("Paused").font(Fonts.small).foregroundStyle(Palette.amber)
        } else if !session.questions.isEmpty || !session.approvals.isEmpty, let w = working, !session.sideRuns.contains(where: { $0.step == w.id }),
                  let m = model.member(w.owner, in: session) {
            HStack(spacing: 6) {
                Circle().fill(Palette.amber).frame(width: 6, height: 6)
                Text("\(MemberChips.label(m, in: session)) needs you").font(Fonts.smallStrong).foregroundStyle(Palette.amber)
            }
        } else if session.sideRuns.contains(where: { !$0.questions.isEmpty || !$0.approvals.isEmpty }),
                  let r = session.sideRuns.first(where: { !$0.questions.isEmpty || !$0.approvals.isEmpty }) {
            HStack(spacing: 6) {
                Circle().fill(Palette.amber).frame(width: 6, height: 6)
                Text("\(ModelChoice.short(r.model)) needs you").font(Fonts.smallStrong).foregroundStyle(Palette.amber)
            }
        } else {
            if p.working > 1 { Text("\(p.working) working").font(Fonts.small).foregroundStyle(Palette.text3).monospacedDigit() }
        }
    }
}

struct PlanBar: View {
    let done: Int
    let total: Int
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.surface2)
                Capsule().fill(Palette.accent).frame(width: total == 0 ? 0 : g.size.width * CGFloat(done) / CGFloat(total))
            }
        }
        .frame(height: 4)
        .animation(.easeOut(duration: 0.3), value: done)
    }
}

/// One step: its state, what it is, who owns it. In a proposed plan the owner is a menu.
struct PlanStepRow: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let step: TeamPlan.Step
    let live: Bool
    var onJump: (() -> Void)? = nil
    @StateObject private var hover = Box(false)

    var body: some View {
        let owner = model.member(step.owner, in: session)
        let side = session.sideRuns.first { $0.step == step.id }
        let waiting = step.state == .working && (side.map { !$0.questions.isEmpty || !$0.approvals.isEmpty }
            ?? (!session.questions.isEmpty || !session.approvals.isEmpty))
        let index = session.plan?.steps.firstIndex { $0.id == step.id }
        let tag = index.flatMap { session.plan?.tag($0) }
        HStack(spacing: 10) {
            Group {
                switch step.state {
                case .done: Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.green)
                case .working:
                    if waiting { Circle().fill(Palette.amber).frame(width: 7, height: 7) } else { Spinner(tint: owner?.provider.tint ?? Palette.accent).frame(width: 12, height: 12) }
                case .todo: Circle().strokeBorder(Palette.text3, lineWidth: 1.5).frame(width: 12, height: 12)
                }
            }
            .frame(width: 16)
            if live, let destination = destination {
                Button {
                    onJump?()
                    session.jumpTarget = destination
                } label: {
                    HStack(spacing: 5) {
                        Text(step.text).lineLimit(1)
                        Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .medium))
                    }.font(Fonts.panel).foregroundStyle(Palette.text).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Jump to this step")
            } else {
                Text(step.text).font(Fonts.panel).foregroundStyle(Palette.text).lineLimit(live ? 1 : 2)
            }
            if let tag {
                Text(tag).font(.custom("Geist", size: 11).weight(.medium)).foregroundStyle(Palette.text2)
                    .padding(.horizontal, 6).frame(height: 18).background(Palette.surface2, in: RoundedRectangle(cornerRadius: 4))
            }
            Spacer(minLength: 8)
            if live {
                if let owner {
                    HStack(spacing: 6) {
                        Avatar(provider: owner.provider, size: 16)
                        Text(MemberChips.label(owner, in: session)).font(Fonts.small).foregroundStyle(Palette.text2)
                    }
                }
                Text(state(waiting)).font(Fonts.small).foregroundStyle(waiting ? Palette.amber : step.state == .working ? Palette.accent : Palette.text3)
                    .monospacedDigit().frame(width: 96, alignment: .trailing)
            } else {
                ActionPopover(width: 256) {
                    HStack(spacing: 6) {
                        if let owner { Avatar(provider: owner.provider, size: 16) }
                        Text(owner.map { MemberChips.label($0, in: session) } ?? "Lead").font(Fonts.small).foregroundStyle(Palette.text2)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.text3)
                    }
                    .padding(.horizontal, 6).frame(height: 24)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.border))
                } content: { close in
                    ForEach(session.members.filter { !$0.once }) { m in
                        MenuItem(title: "\(MemberChips.label(m, in: session)) · \(m.role.name)", checked: owner?.id == m.id) {
                            close()
                            model.editPlan(session) { p in if let i = p.steps.firstIndex(where: { $0.id == step.id }) { p.steps[i].owner = m.id } }
                        }
                    }
                }.fixedSize()
                .help("Give this step to another model")
                Button { model.editPlan(session) { p in p.steps.removeAll { $0.id == step.id } } } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.text3).frame(width: 20, height: 20)
                }
                .buttonStyle(.plain).opacity(hover.value ? 1 : 0).help("Remove this step")
            }
        }
        .frame(minHeight: 28)
        .onHover { hover.value = $0 }
        .contextMenu {
            if !live, let i = index, i > 0 {
                Button("Wait for the step before") { model.editPlan(session) { p in p.steps[i].needs = nil } }
                Button("Start at once with the step before") { model.editPlan(session) { p in p.steps[i].needs = p.needs(i - 1) } }
            }
        }
    }

    private var destination: UUID? {
        if step.state == .done { return session.messages.last { $0.step == step.id }?.id }
        guard step.state == .working else { return nil }
        return session.messages.last { $0.pass?.stepID == step.id }?.id
    }

    private func state(_ waiting: Bool) -> String {
        if waiting { return "Needs you" }
        switch step.state {
        case .done:
            guard let a = step.started, let b = step.ended else { return "Done" }
            return "Done · " + Self.took(b.timeIntervalSince(a))
        case .working: return "Working"
        case .todo: return session.plan?.steps.first(where: { $0.state != .done })?.id == step.id ? "Up next" : ""
        }
    }

    static func took(_ t: TimeInterval) -> String { t < 60 ? "\(max(1, Int(t)))s" : "\(Int(t / 60))m" }
}

/// Under the Lead's reply: the plan it proposes. Change owners, remove or add steps, then Start.
struct PlanProposal: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @StateObject private var adding = Box("")
    @FocusState private var addFocused: Bool

    var body: some View {
        if let p = session.plan, p.phase == .proposed {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "checklist").font(.system(size: 12)).foregroundStyle(Palette.text)
                    Text("Plan").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                    Text("\(p.steps.count) steps").font(Fonts.small).foregroundStyle(Palette.text3)
                }
                .frame(height: 24)
                ForEach(p.steps) { st in PlanStepRow(session: session, step: st, live: false) }
                HStack(spacing: 8) {
                    Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.text3).frame(width: 16)
                    TextField("Add a step", text: $adding.value).textFieldStyle(.plain).font(Fonts.panel).foregroundStyle(Palette.text)
                        .focused($addFocused)
                        .onSubmit {
                            let t = adding.value.trimmingCharacters(in: .whitespaces)
                            guard !t.isEmpty, let lead = session.members.first(where: { $0.role == .lead }) else { return }
                            model.editPlan(session) { p in
                                let at = p.steps.count > 1 ? p.steps.count - 1 : p.steps.count   // before the Lead's sum-up
                                p.steps.insert(.init(text: t, owner: lead.id), at: at)
                            }
                            adding.value = ""
                        }
                }
                .frame(height: 28)
                HStack(spacing: 8) {
                    Spacer()
                    Button("Drop") { model.dropPlan(session) }.buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                        .padding(.horizontal, 12).frame(height: 28)
                    Button { model.startPlan(session) } label: {
                        Text("Start").font(Fonts.smallStrong).foregroundStyle(.white).padding(.horizontal, 14).frame(height: 28)
                            .background(Palette.accentFill, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain).disabled(session.isWorking || p.steps.isEmpty)
                    .help("Start the team on this plan")
                }
                .padding(.top, 4)
            }
            .padding(12)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border))
        }
    }
}

// MARK: In the chat

/// Work passed from one model to another: who to whom, what for, and how it's going. Opens to what went
/// over and what came back.
struct PassLine: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let message: ChatMessage
    let pass: PlanPass
    @StateObject private var open = Box(false)

    private var step: TeamPlan.Step? {
        guard let plan = session.plan else { return nil }
        if let id = pass.stepID {
            guard let st = plan.steps.first(where: { $0.id == id }) else { return nil }
            guard session.messages.last(where: { $0.pass?.stepID == id })?.id == message.id else { return nil }
            return st
        }
        if let proposed = plan.proposedIn, let start = session.messages.firstIndex(where: { $0.id == proposed }),
           !session.messages[start...].contains(where: { $0.id == message.id }) { return nil }
        let matching = plan.steps.filter { $0.text == pass.step && model.member($0.owner, in: session)?.model == pass.to }
        return matching.count == 1 ? matching.first : nil
    }
    private var reply: ChatMessage? {
        guard let id = pass.stepID ?? step?.id else { return nil }
        guard let i = session.messages.lastIndex(where: { $0.step == id && $0.speaker == pass.to }),
              pass.stepID == nil || session.messages[..<i].last(where: { $0.pass?.stepID == id })?.id == message.id else { return nil }
        return session.messages[i]
    }
    private var got: Handoff? { reply?.handoff }
    private var took: String? {
        guard let a = step?.started, let b = step?.ended else { return nil }
        return PlanStepRow.took(b.timeIntervalSince(a))
    }

    var body: some View {
        let own = pass.from == pass.to
        let small = !open.value
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(Motion.reduced ? nil : .easeOut(duration: 0.15)) { open.value.toggle() } } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        if own { face(pass.to, named: true); Text("started").font(Fonts.small).foregroundStyle(Palette.text3) }
                        else {
                            face(pass.from, named: !small)
                            Image(systemName: "arrow.right").font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.text3)
                            face(pass.to, named: !small)
                        }
                        if small { Text(pass.step).font(Fonts.panel).foregroundStyle(Palette.text2).lineLimit(1) }
                        Spacer(minLength: 8)
                        state
                        if step?.state == .done || reply != nil {
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.text3)
                                .rotationEffect(.degrees(open.value ? 90 : 0))
                        }
                    }
                    if !small {
                        Text(pass.step).font(Fonts.panel.weight(.medium)).foregroundStyle(Palette.text).multilineTextAlignment(.leading)
                            .lineLimit(open.value ? nil : 2)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open.value, step?.state == .done || reply != nil {
                Rectangle().fill(Palette.border).frame(height: 1).padding(.vertical, 4)
                if let reply {
                    Button { session.jumpTarget = reply.id } label: {
                        Label("View reply", systemImage: "arrow.up.right")
                    }.buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.accent)
                }
                if let got {
                    label("Passed over")
                    line("text.bubble", "\(got.messages) \(got.messages == 1 ? "message" : "messages")" + (got.from.isEmpty ? "" : " from " + ListFormatter.localizedString(byJoining: got.from)))
                    ForEach(got.work ?? [], id: \.self) { line("wrench.and.screwdriver", $0) }
                }
                if let done = step?.done {
                    label("Sent back").padding(.top, got == nil ? 0 : 6)
                    Text(done).font(Fonts.panel).foregroundStyle(Palette.reading).fixedSize(horizontal: false, vertical: true)
                    ForEach(step?.decided ?? [], id: \.self) { line("checkmark", $0) }
                }
            }
        }
        .padding(.horizontal, small ? 0 : 12).padding(.vertical, small ? 2 : 10)
        .background(small ? .clear : Palette.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(small ? .clear : waiting ? Palette.amber : Palette.border))
    }

    private var waiting: Bool {
        guard let step, step.state == .working else { return false }
        if let run = session.sideRuns.first(where: { $0.step == step.id }) {
            return !run.approvals.isEmpty || !run.questions.isEmpty
        }
        return !session.approvals.isEmpty || !session.questions.isEmpty || !session.plans.isEmpty
    }

    @ViewBuilder private var state: some View {
        switch step?.state {
        case .working where waiting:
            Circle().fill(Palette.amber).frame(width: 8, height: 8)
            Text("Needs you").font(Fonts.smallStrong).foregroundStyle(Palette.amber)
        case .working:
            Spinner(tint: Provider.of(pass.to).tint)
            if let a = step?.started { Text(a, style: .timer).font(Fonts.small).foregroundStyle(Palette.text2).monospacedDigit().fixedSize() }
        case .done:
            Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.green)
            Text(took.map { "Done in " + $0 } ?? "Done").font(Fonts.small).foregroundStyle(Palette.text2)
        default:
            Text(message.date, format: .dateTime.hour().minute()).font(Fonts.small).foregroundStyle(Palette.text3)
        }
    }

    private func face(_ id: String, named: Bool) -> some View {
        HStack(spacing: 6) {
            Avatar(provider: Provider.of(id), size: 16)
            if named { ModelName(name: ModelChoice.short(id), provider: Provider.of(id)) }
        }
    }
    private func label(_ s: String) -> some View { Text(s).font(Fonts.small).foregroundStyle(Palette.text3) }
    private func line(_ icon: String, _ s: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon).font(.system(size: 10)).foregroundStyle(Palette.text3).frame(width: 14)
            Text(s).font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A finished step's reply, folded to one row: who, the step, what it did. Opens to the full reply.
struct FoldedStep<Full: View>: View {
    let message: ChatMessage
    let step: TeamPlan.Step?
    var initiallyOpen = false
    @ViewBuilder let full: () -> Full
    @StateObject private var choice = Box<Bool?>(nil)
    private var open: Bool { choice.value ?? initiallyOpen }
    @StateObject private var found = Box<[MadePicture]?>(nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Button { withAnimation(Motion.reduced ? nil : .easeOut(duration: 0.15)) { choice.value = !open } } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Avatar(provider: Provider.of(message.speaker ?? ""), size: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                ModelName(name: message.agent, provider: message.provider, size: 12)
                                if let role = message.role, !role.isEmpty {
                                    Text(role).font(Fonts.small).foregroundStyle(Palette.text2).fixedSize()
                                }
                                Text(step?.text ?? "Step").font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
                                if let work = message.steps, work.contains(where: { $0.kind == .edit && !$0.failed }) {
                                    EditCards.delta(EditCards.total(work)).font(Fonts.small).monospacedDigit().fixedSize()
                                }
                            }
                            if let d = step?.done { Text(d).font(Fonts.panel).foregroundStyle(Palette.reading).fixedSize(horizontal: false, vertical: true) }
                        }
                        Spacer(minLength: 8)
                        if let a = step?.started, let b = step?.ended {
                            Text(PlanStepRow.took(b.timeIntervalSince(a))).font(Fonts.small).foregroundStyle(Palette.text3)
                        }
                        Text(open ? "Hide" : "Show").font(Fonts.smallStrong).foregroundStyle(Palette.accent)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // Folded or not, what it made stays in sight. Open, the reply shows its own.
                let pictures = (found.value ?? MadePicture.known(message.id)).filter { !open || !$0.shown }
                if !pictures.isEmpty {
                    ViewThatFits(in: .horizontal) { row(pictures, 6); row(pictures, 3); row(pictures, 1) }
                        .padding(.leading, 42).padding(.trailing, 12).padding(.bottom, 12)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border))
            if open { full() }
        }
        .environment(\.pictureGroup, (found.value ?? MadePicture.known(message.id)).map { URL(fileURLWithPath: $0.path) })
        .task(id: message.id) {
            let m = message, since = step?.started, folder = AppModel.shared.selected?.folder
            found.value = await MadePicture.find(m.id) { MadePicture.all(in: [m], since: since, folder: folder) }
        }
    }

    private func row(_ all: [MadePicture], _ most: Int) -> some View {
        HStack(spacing: 8) {
            ForEach(all.prefix(most), id: \.path) { Thumb(picture: $0) }
            if all.count > most { Text("and \(all.count - most) more").font(Fonts.small).foregroundStyle(Palette.text3).fixedSize() }
        }
    }
}

/// The team's update: done, decided, what needs you (answered right here), and at the end the files and tokens.
struct ReportCard: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let message: ChatMessage
    let report: TeamReport
    @StateObject private var found = Box<[MadePicture]?>(nil)
    @StateObject private var every = Box(false)
    @StateObject private var filter = Box<String?>(nil)
    @StateObject private var width = Box<CGFloat>(648)   // inside the card, in a full-width chat

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: report.final ? "checkmark" : "waveform.path.ecg").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(report.final ? Palette.green : Palette.text)
                Text(report.final ? "Done" : "Update from the team").font(Fonts.bodyStrong).foregroundStyle(Palette.text)
                Text("\(report.stepsDone) of \(report.stepsTotal) steps · \(report.minutes) min")
                    .font(Fonts.small).foregroundStyle(Palette.text3).lineLimit(1)
                Spacer(minLength: 0)
                reportTools
            }
            .background(GeometryReader { g in Color.clear
                .onAppear { width.value = g.size.width }
                .onChange(of: g.size.width) { _, w in width.value = w } })
            section(report.final ? "What you have now" : "Done", report.done)
            section("Decided", report.decided)
            if !report.asks.isEmpty { needs }
            if report.final {
                // The whole team's work, so the page is here whoever started it.
                let part = work.filter { $0.author == .claude }
                let pictures = found.value ?? MadePicture.known(message.id)
                let videos = VideoResults(part.map(\.text).joined(separator: "\n"), folder: session.folder).urls
                VStack(alignment: .leading, spacing: 0) {
                    if !pictures.isEmpty { grid(pictures) }
                    ForEach(videos, id: \.self) { url in
                        VideoPreview(url: url).padding(.top, pictures.isEmpty && videos.first == url ? 0 : 14)
                    }
                    SeeIt(text: part.reversed().map(\.text).first { SeeIt.page($0, []) != nil } ?? "", steps: part.flatMap { $0.steps ?? [] },
                          folder: session.folder, latest: session.messages.last { $0.report != nil }?.id == message.id,
                          shown: Set(pictures.map(\.path) + videos.map(\.path)), above: pictures.isEmpty && videos.isEmpty ? 0 : 14)
                }
                totals
            }
        }
        .task(id: message.id) {
            guard report.final else { return }
            let work = Array(work), folder = session.folder
            // The report keeps whole minutes, so one more to be sure of the first step's pictures.
            let since = message.date.addingTimeInterval(-60 * Double(report.minutes + 1))
            found.value = await MadePicture.find(message.id) {
                MadePicture.all(in: work.filter { $0.author == .claude }, since: since, folder: folder, except: work.filter { $0.author == .you }.flatMap { $0.files ?? [] })
            }
        }
        .padding(16)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }

    private var replies: [ChatMessage] {
        let ids = report.stepIDs.map { Set($0) }
        return work.filter { m in
            guard let id = m.step else { return false }
            return ids?.contains(id) ?? true
        }
    }

    @ViewBuilder private var reportTools: some View {
        let names = Set((report.done + report.decided).map(\.model)).sorted()
        if names.count > 1 {
            ActionPopover(width: 208) {
                if let name = filter.value { Text(ModelChoice.short(name)).font(Fonts.smallStrong) }
                else { Image(systemName: "line.3.horizontal.decrease.circle") }
            } content: { close in
                MenuItem(title: "All teammates", checked: filter.value == nil) { close(); filter.value = nil }
                ForEach(names, id: \.self) { name in
                    MenuItem(title: ModelChoice.short(name), checked: filter.value == name) { close(); filter.value = name }
                }
            }
            .help("Filter updates by teammate").accessibilityLabel("Filter updates by teammate")
        }
        let available = replies.filter { filter.value == nil || $0.speaker == filter.value }
        if !available.isEmpty {
            ActionPopover(width: 320) {
                Image(systemName: "list.bullet")
            } content: { close in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(available) { m in
                            let action = report.done.first { $0.stepID == m.step }?.text ?? m.text
                            MenuItem(title: m.agent, subtitle: String(action.prefix(72))) {
                                close()
                                session.jumpTarget = m.id
                            }
                        }
                    }
                }
                .frame(height: min(CGFloat(available.count) * 70, 320))
            }
            .help("Jump to a step").accessibilityLabel("Jump to a step")
        }
    }

    private var work: ArraySlice<ChatMessage> {
        let end = session.messages.firstIndex { $0.id == message.id } ?? session.messages.endIndex
        var since = session.messages[..<end].lastIndex { $0.report?.final == true }.map { $0 + 1 } ?? 0
        if let start = session.messages[since..<end].lastIndex(where: { $0.planned == true }) {
            since = session.messages[since..<start].lastIndex { $0.author == .you } ?? start
        }
        return session.messages[since..<end]
    }

    /// The finished pictures. The steps' replies are folded, so without this you'd have to ask for them.
    static func pictures(_ replies: [ChatMessage], since: Date? = nil, folder: URL? = nil) -> [MadePicture] {
        MadePicture.all(in: replies, since: since, folder: folder)
    }

    /// Two across, filling the card; one across when it's narrow; one alone as wide as it goes. With an odd number
    /// the first leads at full width, so no row is left half empty.
    private func grid(_ all: [MadePicture]) -> some View {
        let list = every.value ? all : Array(all.prefix(6))
        let across = list.count > 1 && width.value >= 520 ? 2 : 1
        let each = floor((width.value - 16 * CGFloat(across - 1)) / CGFloat(across))
        let lead = across == 2 && list.count % 2 == 1 && list[0].wide ? 1 : 0
        return VStack(alignment: .leading, spacing: 16) {
            if lead == 1 { picture(list[0], width.value) }
            ForEach(Array(stride(from: lead, to: list.count, by: across)), id: \.self) { i in
                HStack(alignment: .top, spacing: 16) {
                    ForEach(list[i..<min(i + across, list.count)], id: \.path) { picture($0, each) }
                }
            }
            if all.count > list.count {
                Button("and \(all.count - list.count) more") { withAnimation(Motion.reduced ? nil : .easeOut(duration: 0.15)) { every.value = true } }
                    .buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.text2).hand()
            }
        }
        .environment(\.pictureGroup, all.map { URL(fileURLWithPath: $0.path) })
    }

    private func picture(_ p: MadePicture, _ wide: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ImageBlock(path: p.path, alt: p.alt, maxWidth: min(wide, 680))
            if !p.alt.isEmpty { Text(p.alt).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(2) }
        }
        .frame(width: wide, alignment: .leading)
    }

    @ViewBuilder private func section(_ title: String, _ lines: [TeamReport.Line]) -> some View {
        let visible = lines.filter { filter.value == nil || $0.model == filter.value }
        if !visible.isEmpty {
            let targets = replies
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(Fonts.smallStrong).foregroundStyle(Palette.text3)
                ForEach(visible.indices, id: \.self) { i in
                    let line = visible[i]
                    HStack(alignment: .top, spacing: 10) {
                        Avatar(provider: Provider.of(line.model), size: 18).padding(.top, 1)
                        Text(line.text).font(Fonts.panel).foregroundStyle(Palette.reading)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        if let id = line.stepID, let target = targets.first(where: { $0.step == id }) {
                            Button { session.jumpTarget = target.id } label: {
                                Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .medium))
                                    .frame(width: 20, height: 20)
                            }.buttonStyle(.plain).foregroundStyle(Palette.text2)
                                .help("Jump to \(target.agent)’s reply").accessibilityLabel("Jump to \(target.agent)’s reply")
                        }
                    }
                }
            }
        }
    }

    /// The question, with its answers as buttons while it's still waiting.
    private var needs: some View {
        let live = session.questions.first { q in q.items.contains { i in report.asks.contains { $0.text == i.question } } }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(live == nil ? Palette.text3 : Palette.amber).frame(width: 6, height: 6)
                Text(live == nil ? "Answered" : "Needs you").font(Fonts.smallStrong).foregroundStyle(live == nil ? Palette.text3 : Palette.amber)
            }
            ForEach(report.asks, id: \.self) { a in
                HStack(alignment: .top, spacing: 10) {
                    Avatar(provider: Provider.of(a.model), size: 18)
                    Text(a.text).font(Fonts.panel).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
                }
                if let q = live, let item = q.items.first(where: { $0.question == a.text }), !item.multi {
                    HStack(spacing: 8) {
                        ForEach(item.options.map(\.label), id: \.self) { label in
                            Button { model.answer(q, in: session, answers: [item.question: label]) } label: {
                                Text(label).font(Fonts.smallStrong).foregroundStyle(Palette.text).padding(.horizontal, 12).frame(height: 28)
                                    .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
                                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.leading, 28)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(live == nil ? Color.clear : Palette.amber.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(live == nil ? Palette.border : Palette.amber.opacity(0.25)))
    }

    /// Files the plan's steps changed, and what the team spent.
    @ViewBuilder private var totals: some View {
        let msgs = replies
        let edits = msgs.flatMap { $0.steps ?? [] }.filter { $0.kind == .edit }
        let files = Set(edits.compactMap { $0.detail ?? $0.title })
        let added = edits.reduce(0) { $0 + ($1.added ?? 0) }, removed = edits.reduce(0) { $0 + ($1.removed ?? 0) }
        let ids = Set(report.stepIDs ?? msgs.compactMap(\.step))
        let attempts = msgs + session.hiddenUsage.filter { $0.step.map(ids.contains) == true }
        let tokens = UsageTotals(attempts).total
        let models = Set(attempts.map(\.agent)).count
        if !files.isEmpty || !attempts.isEmpty { VStack(alignment: .leading, spacing: 10) {
            if !files.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "doc").font(.system(size: 12)).foregroundStyle(Palette.text2)
                    Text("\(files.count) \(files.count == 1 ? "file" : "files") changed").font(Fonts.panel).foregroundStyle(Palette.text)
                    if added > 0 { Text("+\(added)").font(Fonts.smallStrong).foregroundStyle(Palette.green).monospacedDigit() }
                    if removed > 0 { Text("−\(removed)").font(Fonts.smallStrong).foregroundStyle(Palette.red).monospacedDigit() }
                    Spacer()
                    Button("Review changes") { model.openPanel(.changes) }.buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                        .padding(.horizontal, 12).frame(height: 28)
                        .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border))
            }
            if !attempts.isEmpty {
                Text("\(tokens.exact) tokens across \(models) \(models == 1 ? "model" : "models")").font(Fonts.small).foregroundStyle(Palette.text3)
            }
        } }
    }
}
