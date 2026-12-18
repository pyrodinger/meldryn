import Foundation

@MainActor func streamUsageParity() {
    let stream = ClaudeStreamUsage()
    func start(_ id: String, read: Int, cached: Int, made: Int) {
        let usage = ["input_tokens": read, "cache_read_input_tokens": cached, "cache_creation_input_tokens": made, "output_tokens": 1]
        stream.observe(["type": "stream_event", "event": ["type": "message_start", "message": ["id": id, "usage": usage]]])
    }
    func delta(_ output: Int) {
        stream.observe(["type": "stream_event", "event": ["type": "message_delta", "usage": ["output_tokens": output]]])
    }
    func result(_ usage: [String: Int], error: Bool = false) -> TokenUse? {
        let events = ClaudeEngine.parse(["type": "result", "is_error": error, "usage": usage], stream: stream)
        return events.compactMap { if case let .turnTokens(t) = $0 { return t }; return nil }.first
    }
    let zero = ["input_tokens": 0, "output_tokens": 0, "cache_read_input_tokens": 0]
    start("a", read: 10, cached: 100, made: 15)
    delta(5); delta(13); delta(13)
    let stopped = result(zero, error: true)
    check("Claude interruption keeps measured snapshots", stopped == TokenUse(read: 125, cached: 100, written: 13, made: 15, partial: true),
          "Do not replace available usage with zeros, add deltas twice or invent missing output")
    check("Claude unknown differs from zero", result(zero, error: true) == nil && result([:]) == nil &&
          result(zero)?.reportedCache == 0, "Previous turn is cleared")
    start("a", read: 90, cached: 10, made: 0)
    delta(9)
    start("b", read: 20, cached: 80, made: 1)
    delta(3)
    let final = result(["input_tokens": 110, "cache_read_input_tokens": 90, "cache_creation_input_tokens": 1, "output_tokens": 30])
    check("Claude final replaces streamed totals", final == TokenUse(read: 201, cached: 90, written: 30, made: 1), "")
    start("a", read: 90, cached: 10, made: 0)
    delta(9)
    start("b", read: 20, cached: 80, made: 1)
    delta(3)
    check("Claude interrupted tool sequence counts separate calls", stream.finish() == TokenUse(read: 201, cached: 90, written: 12, made: 1, partial: true)
          && stream.finish() == nil, "")
    let recent = ClaudeEngine.currentRequest("<conversation_so_far>\nPlot weekly sales, show me a screenshot tomorrow.\n</conversation_so_far>\n\nExplain multiplication.")
    check("Claude reminders ignore historic chart, time and image requests", !ClaudeEngine.wantsChart(recent) &&
          !ClaudeEngine.wantsPicture(recent) && !ClaudeEngine.wantsTime(recent) &&
          ClaudeEngine.wantsChart(ClaudeEngine.currentRequest("<earlier_chat>x</earlier_chat>\nPlot the results.")), "")

    var grok = GrokStreamUsage()
    grok.cancelled = true
    let cancelled: [String: Any] = ["stopReason": "cancelled", "_meta": ["inputTokens": 0, "outputTokens": 0]]
    check("Grok cancellation without usage stays unknown", grok.finish(cancelled) == nil, "")
    for id in ["one", "one", "two"] {
        grok.observe(["responseId": id, "usage": ["input_tokens": 30, "cache_read_input_tokens": 20, "output_tokens": 12]])
    }
    check("Grok cancelled usage deduplicates completed calls", grok.finish(cancelled) == TokenUse(read: 100, cached: 40, written: 24, partial: true), "")
    grok.cancelled = false
    let complete = grok.finish(["_meta": ["inputTokens": 150, "cachedReadTokens": 40, "outputTokens": 50, "reasoningTokens": 6]])
    check("Grok final supersedes snapshots once", complete == TokenUse(read: 150, cached: 40, written: 50, thought: 6), "")
    // Unkeyed response_completed events from the live Grok 4.7 debug and edit turns.
    func call(_ input: Int, _ cache: Int, _ output: Int, _ thought: Int) {
        grok.observe(["usage": ["input_tokens": input, "cache_read_input_tokens": cache,
                                "cache_creation_input_tokens": 0, "output_tokens": output, "reasoning_tokens": thought]])
    }
    grok = GrokStreamUsage()
    call(200, 22784, 77, 42)
    call(250, 22912, 1021, 958)
    let debug = ["_meta": ["inputTokens": 23162, "cachedReadTokens": 22912, "outputTokens": 1021,
                            "reasoningTokens": 958, "totalTokens": 24190]]
    check("Grok debug counts both calls once", grok.finish(debug) ==
          TokenUse(read: 46146, cached: 45696, written: 1098, made: 0, thought: 1000), "")
    call(250, 22912, 1021, 958)
    check("Grok ambiguous unkeyed repeat keeps a lower bound", grok.finish(debug)?.total == 47244 &&
          grok.finish(debug)?.partial == true, "")
    grok = GrokStreamUsage()
    call(1193, 23040, 142, 49)
    call(255, 24192, 73, 12)
    call(240, 24320, 31, 6)
    call(160, 24448, 29, 26)
    let edit = ["_meta": ["inputTokens": 24608, "cachedReadTokens": 24448, "outputTokens": 29, "reasoningTokens": 26]]
    check("Grok edit counts four calls once", grok.finish(edit) ==
          TokenUse(read: 97848, cached: 96000, written: 275, made: 0, thought: 93), "")
    check("Grok interrupted edit keeps all completed calls", grok.finish(cancelled)?.total == 98123 &&
          grok.finish(cancelled)?.partial == true, "")
    let briefing = Briefing()
    let note = briefing.launchNote()
    let cold = briefing.submitted(extra: 41), warm = briefing.submitted(extra: 0)
    if case let .contextBytes(i, m, x) = cold.last, case let .contextBytes(a, b, c) = warm.last {
        check("Launch note and memory counted only on cold send", i + m == note.utf8.count && x == 41 && a + b + c == 0, "")
    } else { check("Launch note recorded", false, "") }
}
