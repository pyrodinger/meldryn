import Foundation

@MainActor func visibilityParity() {
    let legacy = TokenUse(read: 9, cached: 1, written: 1, made: 2)
    let gpt = ChatMessage(author: .claude, text: "Done", steps: [Step(id: "1", kind: .read, tool: "read", title: "read")],
                          speaker: "gpt-6.3-astra", role: "Lead",
                          receipt: TurnReceipt(retry: true, instructionsBytes: 100, memoryBytes: 10, extraBytes: 4, teamBytes: 180, handoffBytes: 32),
                          tokens: TokenUse(read: 100, cached: 70, written: 25, thought: 12),
                          handoff: Handoff(from: ["Claude"], messages: 1, tokens: 45, left: [], sent: "example"))
    let grok = ChatMessage(author: .claude, text: "Started", stopped: true, speaker: "grok-4.7",
                           tokens: TokenUse(read: 20, cached: 0, written: 3, partial: true))
    let pass = ChatMessage(author: .claude, text: "PASS", speaker: "opus", tokens: TokenUse(read: 50, cached: 20, written: 2, made: 4))
    let chat = Session(record: SessionRecord(id: UUID(), title: "Usage", updated: Date(), messages: [gpt, grok],
                                              model: "opus", effort: "high", folder: "/tmp", unread: false))
    chat.background = legacy
    chat.retainUsage(pass)
    let restored = Session(record: chat.record)
    let totals = UsageTotals(restored.countedReplies, background: restored.background)
    let rows = TokensBlock.rows(restored.countedReplies, background: restored.background)
    check("Token panel · retries, hidden calls and legacy background count once",
          totals.total.value == 210 && totals.total.incomplete && totals.total.exact.hasPrefix("≥") &&
          totals.input.value == 179 && totals.output.value == 31 && totals.retried.value == 125 &&
          totals.withTools.value == 125 && totals.stopped.value == 23 && totals.stopped.incomplete &&
          rows.first(where: { $0.id == .claude })?.sums.total.value == 62 &&
          rows.compactMap { $0.sums.total.value }.reduce(0, +) == totals.total.value, "")
    check("Token panel · subsets and estimates stay separate", totals.cached.value == 91 &&
          totals.uncached.value == 88 && totals.created.value == 6 && totals.created.incomplete &&
          totals.reasoning.value == 12 && totals.reasoning.incomplete && totals.instructions.value == 100 &&
          totals.memory.value == 10 && totals.extra.value == 4 && totals.history.value == 32 &&
          totals.team.value == 180 && totals.handoff == 45, "")
    let unknown = ChatMessage(author: .claude, text: "Answer", speaker: "gpt-6.3-astra")
    var known = unknown
    known.tokens = TokenUse(read: 0, cached: 0, written: 0)
    check("Token panel · missing, partial and zero are distinct",
          UsageTotals([unknown]).total.exact == "—" && UsageTotals([known]).total.exact == "0" &&
          UsageTotals([known, unknown]).total.incomplete && UsageTotals([gpt, unknown]).cached.exact.hasPrefix("≥"), "")
}
