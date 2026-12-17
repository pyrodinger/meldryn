import Foundation

@MainActor func takeoverChecks(_ app: AppModel, work: URL) {
    func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.08)) }
    func team() -> (Session, Ear, Ear) {
        let s = app.newSession(), lead = Ear(), reviewer = Ear()
        s.model = "sonnet"; s.engine = lead; s.folder = work; s.gitRoot = ""; s.access = .full
        let r = app.invite("grok-4.7", to: s, once: false)
        s.engines[r.id] = reviewer
        return (s, lead, reviewer)
    }
    let error = "503 service unavailable"
    do {
        let (s, lead, writer) = team()
        let member = s.members[1]
        app.setRole(.builder, of: member.id, in: s)
        let step = TeamPlan.Step(text: "Update files", owner: member.id, state: .working)
        let run = SideRun(step: step.id, member: member.id, model: member.model)
        writer.access = .ask
        run.engine = writer
        s.sideRuns = [run]
        s.plan = TeamPlan(goal: "Ship", steps: [step], phase: .running)
        app.send("@Sonnet update the same files", in: s)
        check("takeover: a direct request waits for another writer", lead.got.isEmpty, "turns \(lead.got.count)")
        app.sideEvents([.text("Finished"), .turnDone(error: nil)], run: run, in: s)
        check("takeover: the writer hands back once", lead.got.count == 1 && lead.got[0].contains("Finished"), "turns \(lead.got.count)")
        app.delete(s)
    }
    do {
        let (s, lead, _) = team()
        app.send("@Grok review the change", in: s)
        app.finish(s, error: error); settle()
        app.finish(s, error: "offline")
        app.askInstead("sonnet", in: s)
        check("takeover: retrying a failed review keeps the access limit", lead.got.count == 2 && lead.access == .plan, lead.access.name)
        app.delete(s)
    }
    do {
        let (s, _, reviewer) = team()
        app.send("Build it", in: s)
        app.finish(s, error: "offline")
        app.askInstead("grok-4.7", in: s)
        check("takeover: choosing a reviewer cannot promote it to builder", reviewer.got.count == 1 && reviewer.access == .plan && s.current?.role == .reviewer, reviewer.access.name)
        app.delete(s)
    }
    do {
        let (s, lead, _) = team()
        app.send("Hello", in: s); app.finish(s, error: nil)
        app.setAccess(s, .plan)
        app.send("Review it", in: s)
        check("takeover: a warm engine keeps the user's lower access", lead.access == .plan, lead.access.name)
        app.delete(s)
    }
    do {
        let (s, lead, _) = team()
        app.send("@Grok check the change", in: s)
        app.finish(s, error: error); settle()
        check("takeover: a Lead covering a reviewer can only review", lead.access == .plan && lead.got.first?.contains("Don't change files") == true, lead.access.name)
        app.finish(s, error: nil)
        app.send("Now build", in: s)
        check("takeover: the Lead's next job keeps its own access", lead.access == .full && lead.got.count == 2, lead.access.name)
        app.delete(s)
    }
    do {
        let (s, lead, reviewer) = team()
        app.send("@Grok check it", in: s)
        let approval = Approval(id: "waiting", tool: "Bash", summary: "Read", input: Data())
        app.hear([.text("Results ready"), .approval(approval)], from: lead, in: s)
        app.hear([.text("@Sonnet finish"), .turnDone(error: nil)], from: reviewer, in: s)
        check("takeover: a background approval comes before the handoff", lead.got.isEmpty && s.approvals.first?.id == approval.id, "turns \(lead.got.count), approvals \(s.approvals.count)")
        app.answer(approval, in: s, allow: false)
        app.hear([.turnDone(error: nil)], from: lead, in: s)
        check("takeover: background completion starts exactly one handoff", s.isWorking && s.engine === lead && lead.got.count == 1 && lead.got[0].contains("@Sonnet finish") && s.messages.contains { $0.text == "Results ready" }, "turns \(lead.got.count)")
        app.delete(s)
    }
    do {
        let (s, _, reviewer) = team()
        let member = s.members[1]
        let side = TeamPlan.Step(text: "Check it", owner: member.id, state: .working)
        s.plan = TeamPlan(goal: "Ship", steps: [side], phase: .running)
        let run = SideRun(step: side.id, member: member.id, model: member.model)
        run.engine = Ear()
        s.sideRuns = [run]
        app.send("@Grok where is it?", in: s)
        check("takeover: direct request waits for a busy side step", reviewer.got.isEmpty, "turns \(reviewer.got.count)")
        app.sideEvents([.text("Found it."), .turnDone(error: nil)], run: run, in: s)
        settle()
        let prompt = reviewer.got.last ?? ""
        check("takeover: the waiting request is answered once", reviewer.got.count == 1 && prompt.contains("where is it?") && !prompt.contains("Your step:"), "turns \(reviewer.got.count)")
        app.delete(s)
    }
    do {
        let (s, lead, reviewer) = team()
        app.send("@Grok review", in: s)
        app.hear([.text("Previous work"), .turnDone(error: nil)], from: lead, in: s)
        app.hear([.exited], from: lead, in: s)
        app.hear([.text("@Sonnet finish"), .turnDone(error: nil)], from: reviewer, in: s)
        check("takeover: an idle exit after a background answer cannot stall the handoff",
              s.isWorking && lead.got.count == 1 && s.messages.contains { $0.text == "Previous work" }, "\(lead.got.count)")
        app.delete(s)
    }
    for foregroundFirst in [true, false, nil] as [Bool?] {
        let (s, lead, _) = team()
        let reviewer = s.members[1], replacement = Ear()
        if foregroundFirst != nil {
            s.access = .plan
            let builder = app.invite("gpt-6.2-sol", to: s, once: false)
            s.engines[builder.id] = replacement
        }
        s.messages.append(ChatMessage(author: .you, text: "Ship it"))
        let side = TeamPlan.Step(text: "Check it", owner: reviewer.id, state: .working, needs: [])
        s.plan = TeamPlan(goal: "Ship", steps: [.init(text: "Build it", owner: s.members[0].id), side], phase: .running)
        let run = SideRun(step: side.id, member: reviewer.id, model: reviewer.model)
        run.engine = Ear()
        s.sideRuns = [run]
        app.runNextStep(s)
        if foregroundFirst == true { app.finish(s, error: error) }
        app.sideEvents([.text("Checked parser.swift"), .turnDone(error: error)], run: run, in: s)
        if foregroundFirst != true { s.live = "Partial build"; app.finish(s, error: foregroundFirst == nil ? nil : error) }
        settle()
        if let foregroundFirst {
            check("takeover: both failures recovered, foreground first \(foregroundFirst)", s.plan?.phase == .running && replacement.got.count == 1 && s.plan?.steps.allSatisfy { $0.owner == s.members[2].id } == true, "phase \(s.plan!.phase), turns \(replacement.got.count)")
        } else {
            let job = lead.got.last ?? ""
            check("takeover: a busy Lead receives partial side work", lead.got.count == 2 && job.contains("Checked parser.swift"), "turns \(lead.got.count)")
            check("takeover: side review stays read-only", lead.access == .plan && job.contains("Don't change files"), lead.access.name)
        }
        app.delete(s)
    }
}
