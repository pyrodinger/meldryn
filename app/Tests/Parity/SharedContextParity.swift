import Foundation

@MainActor func sharedContextParity() {
    let app = AppModel.shared
    let lead = Member(model: "sonnet", effort: "medium", role: .lead, nativeId: "lead-thread")
    let peer = Member(model: "gpt-6.3-astra", effort: "high", role: .builder, nativeId: "peer-thread")
    let original = "Keep scope, no deletion. " + String(repeating: "component ", count: 180) + " Preserve version 3.14159."
    let old = ChatMessage(author: .you, text: original)
    let chat = Session(record: SessionRecord(id: UUID(), title: "Context", updated: Date(), messages: [old],
        claudeSessionId: lead.nativeId, model: lead.model, effort: lead.effort, folder: "/tmp", unread: false))
    chat.members = [lead, peer]
    chat.speaker = lead.id
    let first = Meter(ready: true)
    let opening = app.teamPrompt(for: lead, in: chat, meter: first)
    chat.members[0].acknowledge(1, in: chat, meter: first)
    let correction = "Actually keep version 3.1415926, no exceptions."
    chat.messages += [ChatMessage(author: .claude, text: "Proposal A", thinking: "PRIVATE", speaker: peer.model),
                      ChatMessage(author: .claude, text: "I disagree with A.", speaker: peer.model),
                      ChatMessage(author: .you, text: correction)]
    let loaded = Session(record: chat.record)
    let parked = Session(record: chat.record)
    let idle = ClaudeEngine(sessionId: lead.nativeId, model: lead.model, effort: lead.effort, folder: parked.folder) { _ in }
    parked.engines[lead.id] = idle
    parked.speaker = peer.id
    parked.members[1].seen = 1
    app.hear([.notice("Compacted", warn: false, key: "compact")], from: idle, in: parked)
    check("Delta · a parked compaction invalidates only its owner",
          parked.members[0].seen == 0 && parked.members[1].seen == 1 && parked.speaker == peer.id, "")
    let coming = loaded.members[0], next = Meter(ready: true)
    let prompt = app.teamPrompt(for: coming, in: loaded, meter: next)
    check("Delta · confirmed thread gets both opinions and correction once after restart",
          opening.contains(original) && !prompt.contains(original) && prompt.contains(correction) &&
          prompt.contains("Proposal A") && prompt.contains("I disagree") && !prompt.contains("PRIVATE") &&
          !prompt.contains("one writer at a time") && (next.receipt.reusedInstructionBytes ?? 0) > 0, "")
    let restore = AppModel.teamRecovery(for: coming, in: loaded, meter: next)
    loaded.messages.append(ChatMessage(author: .you, text: "Later unrelated question"))
    let full = restore() + prompt
    check("Delta · recovery carries omitted instructions and history exactly once",
          [original, correction, "Proposal A", "Delegate when useful"].allSatisfy { full.components(separatedBy: $0).count == 2 }
          && !full.contains("Later unrelated") && next.receipt.recoveryBytes == restore().utf8.count, "")
    var replacement = coming
    replacement.nativeId = "replacement"
    let swapped = app.prompt(for: replacement, in: loaded)
    replacement.nativeId = nil
    check("Delta · replaced and missing thread receive original instructions", swapped.contains(original) &&
          app.prompt(for: replacement, in: loaded).contains(original), "")
    loaded.members[1].role = .reviewer
    let changed = app.prompt(for: coming, in: loaded)
    check("Delta · roster change resends rules but skips retained messages",
          changed.contains("Reviewer") && changed.contains("Delegate when useful") && !changed.contains(original), "")
    loaded.messages[0] = ChatMessage(author: .you, text: "Replacement boundary")
    check("Delta · rewind invalidates stale offset", app.prompt(for: coming, in: loaded).contains("Replacement boundary"), "")
    chat.meter = next
    chat.told = chat.messages.count
    app.turnEnded(chat, stopped: true, failed: false)
    check("Delta · cancelled turn doesn't acknowledge an unread correction", chat.members[0].seen == 1 &&
          app.prompt(for: chat.members[0], in: chat).contains(correction), "")
    chat.told = chat.messages.count
    app.handle([.notice("Compacted", warn: false, key: "compact")], in: chat)
    app.turnEnded(chat, stopped: false, failed: false)
    check("Delta · compacted thread rebuilds even after success", chat.members[0].seen == 0 &&
          app.prompt(for: chat.members[0], in: chat).contains(original), "")
    let task = TeamPlan.Step(text: "Compare", owner: peer.id, state: .done, done: "Compared", decided: ["Use strict equality"])
    chat.plan = TeamPlan(goal: "Fix", steps: [task, .init(text: "Verify", owner: lead.id, state: .working)], phase: .running)
    chat.messages.append(ChatMessage(author: .claude, text: "Evidence", speaker: peer.model, step: task.id))
    chat.covering = "Only for foreground"
    let side = app.teamPrompt(for: lead, in: chat, side: true)
    check("Delta · side request preserves reported decisions and leaves foreground takeover alone",
          side.contains("Use strict equality") && !side.contains("Only for foreground") && chat.covering != nil, "")
    chat.plan = nil
    let logs = String(repeating: "Test case AuthRefreshTests.testExpiredBearerInvalidatesTheOldSession passed 300 cases\n", count: 60)
    let steps = [logs, logs, logs + "Failed 17"].enumerated().map { i, text in
        Step(id: "\(i)", kind: .command, tool: "Bash", title: "test \(i)", output: text, failed: i == 2, done: true)
    }
    let msg = ChatMessage(author: .claude, text: "Check tests", steps: steps, speaker: peer.model)
    chat.messages.append(msg)
    let work = app.prompt(for: lead, in: chat)
    check("Delta · equivalent logs retain command identity and failure", work.contains("same output as step 1") &&
          work.contains("testExpiredBearer") && work.contains("test 1") && work.contains("test 2") && work.contains("(failed)") && work.contains("Failed 17"), "")
    var request = ChatMessage(author: .claude, text: "Output request", speaker: lead.model)
    request.handoff = AppModel.handoff([msg], sent: "partial")
    request.handoff?.sentRest = true
    chat.messages.append(request)
    let attempt = Meter(ready: true)
    let expanded = app.rest(for: lead.model, in: chat, meter: attempt)
    check("Delta · requested outputs survive a failed dispatch and stay with the recipient",
          expanded?.contains("Failed 17") == true && app.rest(for: peer.model, in: chat) == nil &&
          app.rest(for: lead.model, in: chat, meter: Meter(ready: true)) == expanded, "")
    app.acknowledgeOutputs(attempt, in: chat)
    check("Delta · requested outputs clear on acknowledgement", app.rest(for: lead.model, in: chat) == nil, "")
}
