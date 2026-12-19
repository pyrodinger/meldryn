import Foundation

@MainActor func deliveryParity(work: URL) {
    let suite = "Meldryn.DeliveryFixture.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { return check("Delivery · isolated fixture", false, "") }
    defer { defaults.removePersistentDomain(forName: suite) }
    let now = Date(timeIntervalSince1970: 1_735_689_599)
    let limit = now.addingTimeInterval(301)
    var state = UsageLedger()
    for offset in [0, 1, 2] {
        state.record(.messageSubmitted, now: now.addingTimeInterval(Double(offset)))
    }
    check("Delivery · manual submissions across UTC midnight count one active day each",
          state.pending.filter { $0.action == .activeDay }.map(\.count) == [1, 1] &&
          state.pending.filter { $0.action == .messageSubmitted }.map(\.count) == [1, 2], "")

    let batch = state.batch()
    guard let last = batch.last else { return check("Delivery · batch", false, "") }
    let originalID = state.requestID
    let deadline = PostHogEndpoint.retryAfter("Wed, 01 Jan 2025 00:05:00 GMT", now: now)
    let retry = PostHogEndpoint.Delivery(retry: [last.id], retryAfter: deadline)
    state.finish(retry, now: now)
    state.record(.chatStarted)
    state.save(defaults: defaults)
    guard var restored = UsageLedger.restore(enabled: true, reset: false, defaults: defaults) else {
        return check("Delivery · restore", false, "")
    }
    let next = restored.batch()
    check("Delivery · partial resend retains event ID, batch ID, timestamp, delay and separate new events",
          deadline == limit && (restored.retryAt ?? now) >= limit && next.map(\.id) == [last.id] &&
          next.first?.at == last.at && restored.requestID == originalID && restored.created == state.created &&
          restored.attempt == 2 && restored.pending.count == 1, "")
    for _ in 3...PostHogEndpoint.maxAttempts {
        restored.finish(retry, now: now)
        _ = restored.batch()
    }
    var interrupted = restored
    restored.finish(retry, now: now)
    check("Delivery · final retry never restarts, even if interrupted before acknowledgment",
          restored.batch().map(\.name) == ["chat_started"] && interrupted.batch().map(\.name) == ["chat_started"] &&
          interrupted.attempt == 1 && interrupted.requestID != originalID && restored.requestID != originalID, "")

    for i in 0..<300 { state.record(.chatStarted, now: now.addingTimeInterval(Double(i) * 86400)) }
    state.save(defaults: defaults)
    check("Delivery · queue cap keeps the in-flight request intact",
          state.pending.count == 256 && state.sending.map(\.id) == [last.id], "")
    let disabled = UsageLedger.restore(enabled: false, reset: false, defaults: defaults)
    let fresh = UsageLedger.restore(enabled: true, reset: false, defaults: defaults)
    check("Delivery · opt-out clears saved identity, pending events and in-flight retries",
          disabled == nil && fresh?.installation != state.installation && fresh?.sending.isEmpty == true &&
          fresh?.pending.isEmpty == true && fresh?.retryAt == nil, "")

    let reading = Reading(provider: "openai", ready: true, prep: 0, total: 0, tools: 0, steps: 0,
                          reply: UUID(), outcome: "done")
    var tainted = UsageLedger()
    tainted.since = now
    tainted.reply(reading, members: [], version: "PRIVATE")
    guard let i = tainted.pending.firstIndex(where: { $0.dimensions != nil }) else {
        return check("Delivery · restored dimensions fixture", false, "")
    }
    tainted.pending[i].dimensions?.model = "PRIVATE"
    tainted.pending[i].dimensions?.effort = "PRIVATE"
    tainted.pending[i].dimensions?.role = "PRIVATE"
    tainted.pending[i].dimensions?.outcome = "PRIVATE"
    _ = tainted.batch()
    tainted.save(defaults: defaults)
    let wire = UsageLedger.restore(enabled: true, reset: false, defaults: defaults)?.sending.map { $0.event.properties } ?? []
    let bytes = (try? JSONSerialization.data(withJSONObject: wire)) ?? Data()
    check("Delivery · restored free-form dimensions never reach the wire",
          !bytes.isEmpty && wire.count == 2 && !String(decoding: bytes, as: UTF8.self).contains("PRIVATE"), "")

    check("Delivery · only Capture v1 temporary HTTP failures retry, honoring Retry-After",
          [404, 408, 429, 500, 502, 503, 504].allSatisfy { status in
              do { _ = try PostHogEndpoint.received(Data(), status: status, ids: [], retryAfter: limit); return false }
              catch PostHogEndpoint.DeliveryError.deferred(let date) { return date == limit }
              catch { return false }
          } && [204, 302, 400, 401, 402, 413, 415, 501].allSatisfy { status in
              do { _ = try PostHogEndpoint.received(Data(), status: status, ids: [], retryAfter: limit); return false }
              catch PostHogEndpoint.DeliveryError.rejected { return true }
              catch { return false }
          }, "")
    let id = UUID()
    func verdict(_ result: String) -> String {
        let body = Data("{\"results\":{\"\(id.uuidString.lowercased())\":{\"result\":\"\(result)\"}}}".utf8)
        do {
            try PostHogEndpoint.received(body, status: 200, ids: [id]).confirm(id)
            return "accepted"
        } catch PostHogEndpoint.DeliveryError.unavailable { return "retry" }
        catch PostHogEndpoint.DeliveryError.rejected { return "drop" }
        catch { return "unexpected" }
    }
    check("Delivery · single crash and feedback acknowledgments distinguish retry from permanent rejection",
          ["ok", "warning", "future", "drop", "retry"].map(verdict) == ["accepted", "accepted", "accepted", "drop", "retry"], "")
}
