import Foundation

@MainActor func betaParity(_ app: AppModel, work: URL) {
    check("setup: first launch only", SetupView.shouldPresent(completed: false, hasChats: false, wake: false)
          && !SetupView.shouldPresent(completed: true, hasChats: false, wake: false)
          && !SetupView.shouldPresent(completed: false, hasChats: true, wake: false)
          && !SetupView.shouldPresent(completed: false, hasChats: false, wake: true), "")
    let saved = PermissionRule.saved
    let old = ModelPreferences.preferred(.claude)
    let original = ModelPreferences.last
    defer {
        PermissionRule.saved = saved
        ModelPreferences.setPreferred(old, for: .claude)
        ModelPreferences.last = original
        app.banner = nil
    }
    let models = ["gpt-6.2-sol", "gpt-6.10-next", "gpt-6.3-astra"].map { ModelChoice(id: $0, name: $0, hint: "") }
    check("invite: numeric model order", ModelPreferences.ranked(models, provider: .openai).first?.id == "gpt-6.10-next", "")
    ModelPreferences.setPreferred(nil, for: .claude)
    check("invite: first current Claude", ModelPreferences.resolved(.claude) == "fable", "")
    let remaining = ModelChoice.claude.filter { $0.id != "fable" }
    check("invite: newest model already present", InvitationChoices.selection(in: remaining, provider: .claude, picked: nil)?.id == remaining.first?.id, "")
    check("invite: explicit choice never silently changes", InvitationChoices.selection(in: remaining, provider: .claude, picked: "fable") == nil, "")
    ModelPreferences.setPreferred("sonnet", for: .claude)
    check("invite: explicit pin", ModelPreferences.resolved(.claude) == "sonnet", "")
    ModelPreferences.setPreferred("removed", for: .claude)
    check("invite: stale pin needs a choice", ModelPreferences.resolved(.claude) == nil, "")

    let s = app.newSession()
    s.folder = work
    s.model = "opus"
    s.access = .ask
    let ear = Ear()
    s.engine = ear
    func ask(_ command: String, _ tool: String = "Bash") -> Approval {
        Approval(id: UUID().uuidString, tool: tool, summary: "ls", input: Data(),
                 action: RuleAction.make(tool, ["command": command, "cwd": work.path], folder: work))
    }
    let a = ask("npm run test:checkout")
    s.approvals = [a]
    app.answer(a, in: s, allow: true, always: true)
    app.answer(a, in: s, allow: true)
    check("rules: stale clicks ignored", ear.answers == [true], "")
    check("rules: exact action", PermissionRule.permits(ask("npm run test:checkout"), in: s), "")
    check("rules: no command expansion or hidden sends", ["ls", "npm run test:checkout; rm x", "npm run test:checkout\n", "git push"].allSatisfy { !PermissionRule.permits(ask($0), in: s) }, "")
    check("rules: no persistent sends", ["grokbot_send", "mcp__harness-sessions__ask_session", "Artifact", "Write"].allSatisfy { PermissionRule.matching(ask("ls", $0), in: s) == nil }, "")
    check("rules: exact single shell wrapper", ask("/bin/zsh -lc 'ls'").action != nil &&
          ask("/bin/zsh -lc 'ls' && 'ls'").action == nil, "")
    s.access = .plan
    check("rules: plan only", !PermissionRule.permits(a, in: s), "")
    s.access = .ask
    s.model = "sonnet"
    check("rules: model bound", !PermissionRule.permits(a, in: s), "")
    s.model = "opus"
    s.folder = work.appendingPathComponent("another")
    check("rules: project bound", !PermissionRule.permits(a, in: s), "")
    s.folder = work
    PermissionRule.saved = saved
    check("rules: revoke", !PermissionRule.permits(a, in: s), "")
    s.allowedThisSession.insert(s.allowKey("Bash"))
    check("rules: legacy tool grant never applies", !PermissionRule.permits(a, in: s), "")
    let gptDefault = ModelPreferences.effort(.openai)
    let member = app.invite("gpt-6.3-astra", to: s, once: false, effort: "high")
    check("invite: join uses local reasoning", member.effort == "high" && s.members.last?.effort == "high" &&
          ModelPreferences.effort(.openai) == gptDefault, "")
    app.setAccess(.full, of: member.id, in: s)
    check("rules: reviewer stays read-only", s.members.last?.access == .plan, "")
    var unsafe = s.record
    unsafe.speaker = member.id
    unsafe.access = .full
    unsafe.members?[1].access = .full
    let upgraded = Session(record: unsafe)
    check("rules: older reviewer grant downgraded", upgraded.turnAccess == .plan && upgraded.current?.access == .plan && upgraded.restricted, "")
    let chosen = Mention(model: member.model, name: "Astra", detail: member.name, member: member.id)
    s.state = .working(since: Date(), activity: "Testing")
    app.send("Only you", in: s, recipient: chosen)
    check("queue: picked recipient survives serialization", Session(record: s.record).queued.first?.recipient == chosen, "")
    let guest = Mention(model: "grok-4.7", name: "Grok", detail: "Grok", effort: "high")
    app.send("Draft for later", in: s, recipient: guest)
    check("queue: guest cannot join an earlier turn", s.members.count == 2 && s.queued.last?.recipient == guest, "")
    check("invite: queued reasoning survives save", Session(record: s.record).queued.last?.recipient?.effort == "high", "")
    app.setModel(s, model: "sonnet")
    check("rules: cannot switch while busy", s.model == "opus", "")
    s.state = .idle
    s.draftText = "Still typing"
    s.queued = [QueuedMessage(text: "Wait")]
    let file = app.dir.appendingPathComponent(s.id.uuidString + ".json")
    let draft = app.draftFile(s)
    let backup = Store.backup(of: file)
    let damaged = app.dir.appendingPathComponent("Damaged/123-" + file.lastPathComponent)
    let copies = [file, draft, backup, backup.appendingPathExtension("new"), Store.backup(of: draft), damaged]
    app.save(s)
    for copy in copies.dropFirst() { Store.shared.save("Earlier copy", to: copy, backup: false) }
    Store.shared.flush()
    check("delete: fixture includes all copies", copies.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "")
    s.state = .working(since: Date(), activity: "Testing")
    check("delete: blocked if a turn starts before confirmation", !app.canDelete(s), "")
    s.state = .idle
    s.preparingWorktree = true
    check("delete: wait for a worktree in progress", !app.canDelete(s), "")
    s.preparingWorktree = false
    check("delete: an idle chat can be deleted", app.canDelete(s), "")
    app.save(s)
    app.delete(s)
    app.save(s)
    Store.shared.flush()
    check("delete: chat and queued work are gone", s.deleted && s.queued.isEmpty &&
          !app.sessions.contains { $0.id == s.id } && !Workspace.shared.index.recent.contains(s.id), "")
    check("delete: no chat, drafts or backups survive pending and late saves",
          copies.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) }, "")

    func team(_ run: (Session, Ear, Ear, Member, Member) -> Void) {
        let chat = app.newSession()
        defer { app.delete(chat) }
        chat.folder = work
        chat.gitRoot = ""
        chat.model = "opus"
        chat.access = .plan
        let lead = Ear(), peer = Ear()
        chat.engine = lead
        let other = app.invite("gpt-6.3-astra", to: chat, once: false)
        chat.engines[other.id] = peer
        run(chat, lead, peer, chat.members[0], other)
    }
    team { chat, lead, peer, _, other in
        let stale = Mention(model: other.model, name: "Astra", detail: other.name, effort: "low")
        app.send("Read only", in: chat, recipient: stale)
        check("invite: ask once cannot silently become a member turn",
              chat.queued.first?.held == true && lead.got.isEmpty && peer.got.isEmpty, "")
    }
    team { chat, lead, peer, _, _ in
        let grokDefault = ModelPreferences.effort(.grok)
        let warm = Ear()
        warm.effort = "low"
        chat.guestEngines[guest.model] = warm
        chat.guests = [Member(model: guest.model, effort: "low", role: .reviewer, access: .plan, once: true)]
        app.send("Review this", in: chat, recipient: guest)
        check("invite: ask once overrides prior reasoning and stays read-only",
              warm.got.count == 1 && lead.got.isEmpty && peer.got.isEmpty && warm.accesses == [.plan] &&
              warm.effort == "high" && chat.effort == "high" && chat.current?.once == true &&
              ModelPreferences.effort(.grok) == grokDefault, "")
    }
    team { chat, _, _, _, _ in
        let summary = String(repeating: "Decision. ", count: 100) + "Keep the final change."
        chat.messages = [ChatMessage(author: .you, text: "Review")]
        guard var record = LongChat.continuation(chat) else {
            check("continuation: create a team handoff", false, "Could not continue an idle chat")
            return
        }
        record.chatState?.handoff = summary
        let next = Session(record: record)
        next.messages.append(ChatMessage(author: .you, text: String(repeating: "x", count: 900) + "ordinary tail"))
        for i in 1...10 { next.messages.append(ChatMessage(author: .claude, text: "Reply \(i)")) }
        let reviewer = Member(model: "grok-4.7", effort: "high", role: .reviewer, access: .plan)
        next.members.append(reviewer)
        let prompt = app.prompt(for: reviewer, in: next)
        check("continuation: late teammate sees the complete handoff and link",
              prompt.contains(summary) && prompt.contains("Earlier Meldryn session: " + chat.id.uuidString) &&
              !prompt.contains("ordinary tail") && prompt.contains("Reply 10"), "")
    }
    team { chat, lead, peer, original, other in
        let reply = ChatMessage(author: .claude, text: "First reply", speaker: original.model)
        chat.messages.append(reply)
        var item = QueuedMessage(text: "@Opus review", replying: reply.id)
        item.retarget(other.id)
        chat.queued = [item]
        app.sendNow(0, in: chat)
        check("queue: new target wins over quote and leading tag", peer.got.count == 1 && lead.got.isEmpty &&
              chat.turns.isEmpty && chat.messages.last?.replyTo == nil, "")
    }
    team { chat, lead, peer, _, other in
        var item = QueuedMessage(text: "@Grok review", target: other.id, additional: [guest])
        item.retarget(nil)
        chat.target = other.id
        chat.queued = [item]
        chat.queued = Session(record: chat.record).queued
        app.sendNow(0, in: chat)
        check("queue: cleared guest stays cleared after restoring", lead.got.count == 1 && peer.got.isEmpty &&
              chat.members.count == 2 && chat.target == other.id, "")
    }
    team { chat, lead, peer, first, other in
        app.setMemberModel("sonnet", of: first.id, in: chat)
        let options = Mention.options(for: chat) { _ in nil }
        let active = options.first { $0.member == first.id }
        check("mentions: active teammate names the current model", active?.model == "sonnet", "")
        let second = options.first { $0.member == other.id }
        app.send("@Sonnet review", in: chat, recipient: second, additional: [active].compactMap { $0 })
        check("mentions: both opening picks have a turn in order", peer.got.count == 1 && lead.got.isEmpty &&
              chat.turns == [first.id], "")
    }
}
