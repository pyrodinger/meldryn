import Foundation

/// Exercise the production ledger and request encoder without configuring telemetry or sending anything.
func telemetryParity() {
    let token = "phc_" + String(repeating: "x", count: 32)
    func endpoint(_ region: String, key: String = token) -> PostHogEndpoint? {
        PostHogEndpoint(["Region": region, "ProjectToken": key])
    }
    guard let eu = endpoint("eu") else { return check("usage: test endpoint", false, "") }
    check("usage: production ingestion disabled in the parity executable",
          PostHogEndpoint.current == nil, "")
    check("usage: only approved hosts and public project tokens",
          eu.url.host == "eu.i.posthog.com" && endpoint("us")?.url.host == "us.i.posthog.com" &&
          endpoint("us.invalid") == nil && endpoint("eu", key: "phx_" + token) == nil &&
          endpoint("eu", key: token + "\n") == nil && endpoint("eu", key: "") == nil, "")

    let at = Date(timeIntervalSince1970: 1_735_689_599.5) // 2024-12-31 23:59:59.500 UTC
    let next = at.addingTimeInterval(1)
    let version = "0.3.7"
    var actions = UsageLedger()
    for _ in 0..<2 {
        for event in [UsageEvent.firstSeen, .setupStarted, .setupCompleted, .versionAdopted, .activeDay] {
            actions.record(event, now: at, version: version)
        }
        actions.record(.providerConnected, providers: [.claude], now: at, version: version)
    }
    actions.record(.providerConnected, providers: [.grok], now: at, version: version)
    actions.record(.activeDay, now: next, version: version)
    actions.record(.versionAdopted, now: next, version: "0.3.8")
    check("usage: milestones once, provider connections per provider, activity per UTC day and adoption per version",
          actions.pending.count == 9 && actions.pending.allSatisfy { $0.count == 1 }, "")
    for mix: [Provider] in [[.openai, .claude], [.claude, .openai], [.grok, .openai]] {
        actions.record(.modelInvited, providers: mix, now: at, version: version)
    }
    let invites = actions.pending.filter { $0.action == .modelInvited }
    check("usage: aggregates actions by provider mix, independent of member order",
          invites.map(\.count) == [2, 1] && invites.first?.event.properties["providers"] as? String == "claude+openai", "")

    var ledger = UsageLedger()
    ledger.since = at
    let id = UUID()
    var reply = Reading(at: at, provider: "openai", model: "gpt-6.3-astra", effort: "high", role: "Asked once",
                        ready: true, prep: 0, first: 0.1, text: 0.25, total: 1.125, tools: 0, steps: 0,
                        read: 100, cached: 70, made: 5, written: 10, thought: 3, reply: id,
                        build: "PRIVATE", partial: true, outcome: "done")
    var invalid = reply
    invalid.at = at.addingTimeInterval(-1)
    ledger.reply(invalid, members: [], version: version)
    invalid = reply
    invalid.provider = "PRIVATE"
    ledger.reply(invalid, members: [], version: version)
    invalid = reply
    invalid.reply = nil
    ledger.reply(invalid, members: [], version: version)
    ledger.correct(id, TokenUse(read: 1))
    check("usage: ignores pre-consent, unrecognized and unidentified replies and unknown corrections",
          ledger.pending.isEmpty && ledger.receipts.isEmpty, "")

    for _ in 0..<2 { ledger.reply(reply, members: [.claude, .openai], version: version) }
    reply.reply = UUID()
    reply.read = nil; reply.cached = nil; reply.written = nil; reply.partial = nil; reply.text = nil
    ledger.reply(reply, members: [.openai, .claude], version: version)
    reply.reply = UUID()
    reply.read = 0; reply.cached = 0; reply.written = 0
    ledger.reply(reply, members: [.openai, .claude], version: version)
    guard let totals = ledger.pending.first(where: { $0.dimensions != nil })?.counts else {
        return check("usage: expected a summary", false, "")
    }
    check("usage: deduplicates receipts and first success, counts zero separately from unknown",
          ledger.pending.count == 2 && ledger.pending.first?.action == .firstSuccess &&
          ledger.pending.first?.count == 1 && totals.replies == 3 && totals.reported == 2 &&
          totals.cacheReported == 2 && totals.partial == 1, "")
    check("usage: cache and thought tokens are subsets, and only observed text latency is timed",
          totals.input == 100 && totals.output == 10 && totals.cached == 70 && totals.uncached == 30 &&
          totals.timed == 1 && totals.firstMS == 250 && totals.totalMS == 3375, "")

    reply.reply = UUID()
    reply.model = "PRIVATE"; reply.effort = "PRIVATE"; reply.role = "PRIVATE"; reply.outcome = "PRIVATE"
    reply.retry = true
    ledger.reply(reply, members: [.openai], version: version)
    let events = ledger.batch()
    let request = try? eu.request(events, distinctID: ledger.installation, requestID: ledger.requestID,
                                  attempt: ledger.attempt, created: ledger.created)
    guard let request, let bytes = request.httpBody,
          let json = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
          let batch = json["batch"] as? [[String: Any]], batch.count == 3,
          let guest = batch[1]["properties"] as? [String: Any],
          let retry = batch[2]["properties"] as? [String: Any] else {
        return check("usage: encoded action and reply summaries", false, "")
    }
    let body = String(decoding: bytes, as: UTF8.self)
    check("usage: authenticated event batch uses stable request ID and attempt",
          request.url?.scheme == "https" && request.httpMethod == "POST" &&
          request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token &&
          request.value(forHTTPHeaderField: "PostHog-Request-Id") == ledger.requestID.uuidString.lowercased() &&
          request.value(forHTTPHeaderField: "PostHog-Attempt") == "1" && !body.contains(token), "")
    check("usage: opaque installation ID, original timestamp, suppressed geo and profiles",
          zip(batch, events).allSatisfy { row, event in
              let props = row["properties"] as? [String: Any]
              let options = row["options"] as? [String: Bool]
              return row["distinct_id"] as? String == ledger.installation.uuidString.lowercased() &&
                  row["uuid"] as? String == event.id.uuidString.lowercased() &&
                  row["timestamp"] as? String == "2024-12-31T23:59:59.500Z" &&
                  props?["$geoip_disable"] as? Bool == true && props?["$ip"] as? String == "127.0.0.1" &&
                  options?["process_person_profile"] == false
          }, "")
    check("usage: no local receipt IDs or free-form fields in serialized body",
          !body.contains("PRIVATE") && !ledger.receipts.contains { body.lowercased().contains($0.localID.uuidString.lowercased()) } &&
          guest["role"] as? String == "guest" && guest["team"] as? Bool == true &&
          retry["retry"] as? Bool == true && retry["model"] as? String == "other" && retry["outcome"] as? String == "other", "")

    do {
        let saved = try JSONEncoder().encode(ledger)
        var resumed = try JSONDecoder().decode(UsageLedger.self, from: saved)
        resumed.reply(reply, members: [.openai], version: version)
        let final = TokenUse(read: 120, cached: 90, written: 13)
        resumed.correct(id, final)
        resumed.correct(id, final)
        let correction = resumed.pending.first
        check("usage: late correction after relaunch carries only the difference, on the original day",
              resumed.pending.count == 1 && correction?.date == at && correction?.counts.replies == 0 &&
              correction?.counts.input == 20 && correction?.counts.output == 3 &&
              correction?.counts.cached == 20 && correction?.counts.uncached == 0 &&
              correction?.counts.reported == 0 && correction?.counts.partial == -1, "")
        let resent = resumed.batch()
        let second = try eu.request(resent, distinctID: resumed.installation, requestID: resumed.requestID,
                                    attempt: resumed.attempt, created: resumed.created)
        let secondBody = try JSONSerialization.jsonObject(with: second.httpBody ?? Data()) as? NSDictionary
        check("usage: frozen in-flight batch survives relaunch and late corrections",
              resumed.requestID == ledger.requestID && second.value(forHTTPHeaderField: "PostHog-Attempt") == "2" &&
              secondBody?.isEqual(json as NSDictionary) == true, "")
        let retryID = UUID()
        let response = ["results": [events[0].id.uuidString.lowercased(): ["result": "ok"],
                                    events[1].id.uuidString.lowercased(): ["result": "warning"],
                                    events[2].id.uuidString.lowercased(): ["result": "drop"],
                                    retryID.uuidString.lowercased(): ["result": "retry"]]]
        let data = try JSONSerialization.data(withJSONObject: response)
        let result = try PostHogEndpoint.received(data, status: 200, ids: events.map(\.id) + [retryID])
        check("usage: only individually retryable events are retried after a partial acknowledgement",
              result.accepted == [events[0].id, events[1].id] && result.retry == [retryID], "")
        let deadline = PostHogEndpoint.retryAfter("300", now: at)
        check("usage: server delay is respected even on the first retry",
              deadline == at.addingTimeInterval(300) &&
              PostHogEndpoint.nextAttempt(after: 1, retryAfter: deadline, now: at) >= at.addingTimeInterval(300), "")
        check("usage: billing errors and malformed responses are terminal", [402, 200].allSatisfy { status in
            do { _ = try PostHogEndpoint.received(Data(), status: status, ids: []); return false }
            catch PostHogEndpoint.DeliveryError.rejected { return true }
            catch { return false }
        }, "")
        check("usage: temporary failures remain retryable", [408, 429, 503].allSatisfy { status in
            do { _ = try PostHogEndpoint.received(data, status: status, ids: []); return false }
            catch PostHogEndpoint.DeliveryError.unavailable { return true }
            catch { return false }
        }, "")
    } catch { check("usage: restore and delivery simulation", false, "Unexpected codec failure") }
}
