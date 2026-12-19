import Foundation

/// Only the public, write-only project token belongs in the app. Keep PostHog
/// administration and symbol uploads out of the client.
struct PostHogEndpoint {
    let token: String
    let surveyID: String?
    let questions: [String]
    let url: URL

    static let current: Self? = {
        guard Bundle.main.bundleIdentifier == "com.pyrodinger.harness",
              ProcessInfo.processInfo.environment["HARNESS_NO_LIMITS"] == nil,
              let config = Bundle.main.infoDictionary?["MeldrynPostHog"] as? [String: Any] else { return nil }
        return Self(config)
    }()

    init?(_ config: [String: Any]) {
        guard let key = config["ProjectToken"] as? String,
              key.range(of: #"\Aphc_[A-Za-z0-9_-]{20,128}\z"#, options: .regularExpression) != nil,
              let region = config["Region"] as? String, ["eu", "us"].contains(region),
              let url = URL(string: "https://\(region).i.posthog.com/i/v1/analytics/events") else { return nil }
        self.url = url
        token = key
        let ids = config["Questions"] as? [String] ?? []
        if let survey = config["SurveyID"] as? String, UUID(uuidString: survey) != nil,
           ids.count == 4, Set(ids).count == 4, ids.allSatisfy({ UUID(uuidString: $0) != nil }) {
            surveyID = survey
            questions = ids
        } else {
            surveyID = nil
            questions = []
        }
    }

    struct Event {
        let name: String
        let id: UUID
        let at: Date
        let properties: [String: Any]
    }
    enum DeliveryError: Error { case rejected, unavailable, deferred(Date) }

    struct Delivery {
        var accepted = Set<UUID>()
        var retry = Set<UUID>()
        var retryAfter: Date?

        func confirm(_ id: UUID) throws {
            guard !accepted.contains(id) else { return }
            guard retry.contains(id) else { throw DeliveryError.rejected }
            throw retryAfter.map(DeliveryError.deferred) ?? DeliveryError.unavailable
        }
    }

    static let maxAttempts = 5

    static func nextAttempt(after attempt: Int, retryAfter: Date?, now: Date = Date()) -> Date {
        let delay = 30 * pow(2, Double(min(max(attempt, 1), maxAttempts) - 1))
        return max(now.addingTimeInterval(delay), retryAfter ?? now).addingTimeInterval(.random(in: 0...delay / 4))
    }

    static func retryAfter(_ value: String?, now: Date = Date()) -> Date? {
        guard let value else { return nil }
        if let seconds = UInt32(value) { return now.addingTimeInterval(Double(seconds)) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        return formatter.date(from: value)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    func request(_ events: [Event], distinctID: UUID, requestID: UUID, attempt: Int, created: Date) throws -> URLRequest {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("Meldryn/1", forHTTPHeaderField: "User-Agent")
        r.setValue("meldryn/1.0.0", forHTTPHeaderField: "PostHog-Sdk-Info")
        r.setValue(requestID.uuidString.lowercased(), forHTTPHeaderField: "PostHog-Request-Id")
        r.setValue(String(attempt), forHTTPHeaderField: "PostHog-Attempt")
        r.setValue(formatter.string(from: Date()), forHTTPHeaderField: "PostHog-Request-Timestamp")
        let batch: [[String: Any]] = events.map { event in
            var props = event.properties
            props["$geoip_disable"] = true
            props["$ip"] = "127.0.0.1"
            return ["event": event.name, "uuid": event.id.uuidString.lowercased(),
                    "timestamp": formatter.string(from: event.at), "distinct_id": distinctID.uuidString.lowercased(),
                    "options": ["process_person_profile": false], "properties": props]
        }
        r.httpBody = try JSONSerialization.data(withJSONObject: ["created_at": formatter.string(from: created), "batch": batch])
        return r
    }

    // Capture v1 retries only the explicitly transient statuses and events.
    // A malformed 2xx, billing rejection (402), or dropped event is final.
    static func received(_ data: Data, status: Int, ids: [UUID], retryAfter: Date? = nil) throws -> Delivery {
        if [404, 408, 429, 500, 502, 503, 504].contains(status) {
            throw retryAfter.map(DeliveryError.deferred) ?? DeliveryError.unavailable
        }
        guard status == 200, let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = response["results"] as? [String: Any] else { throw DeliveryError.rejected }
        var delivery = Delivery(retryAfter: retryAfter)
        for id in ids {
            guard let result = results[id.uuidString.lowercased()] as? [String: Any],
                  let value = result["result"] as? String, !value.isEmpty else { continue }
            switch value {
            case "retry": delivery.retry.insert(id)
            case "drop": break
            default: delivery.accepted.insert(id) // ok, warning and future values per the capture spec
            }
        }
        return delivery
    }

    func post(_ events: [Event], distinctID: UUID, requestID: UUID, attempt: Int, created: Date) async throws -> Delivery {
        guard (1...Self.maxAttempts).contains(attempt) else { throw DeliveryError.rejected }
        let r = try request(events, distinctID: distinctID, requestID: requestID, attempt: attempt, created: created)
        try Task.checkCancellation()
        let (data, response) = try await Self.session.data(for: r)
        guard let http = response as? HTTPURLResponse else { throw DeliveryError.unavailable }
        return try Self.received(data, status: http.statusCode, ids: events.map(\.id),
                                 retryAfter: Self.retryAfter(http.value(forHTTPHeaderField: "Retry-After")))
    }

}
