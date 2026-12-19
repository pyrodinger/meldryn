import Foundation
import CryptoKit
import Security

/// The complete public wire format. Never encode a SessionRecord or ChatMessage for sharing.
struct ShareSnapshot: Codable, Equatable {
    struct Message: Codable, Equatable {
        enum Author: String, Codable { case user, assistant }
        let author: Author
        let text: String
        let model: String?
        let provider: Provider?
        let role: String?
    }
    let title: String
    let messages: [Message]

    init(_ session: Session) {
        title = session.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Shared chat" : session.title
        var rows = [Message]()
        for m in session.visibleMessages where m.linked != true && m.checkIn == nil && m.pass == nil {
            if let report = m.report {
                for (group, lines) in [("Done", report.done), ("Decisions", report.decided), ("Needs you", report.asks)] {
                    for line in lines where !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        rows.append(Message(author: .assistant, text: line.text, model: ModelChoice.short(line.model),
                                            provider: Provider.of(line.model), role: group))
                    }
                }
                continue
            }
            guard m.author != .notice, m.step == nil else { continue }
            let user = m.author == .you
            let text = user && m.id == session.messages.first?.id
                ? LongChat.visibleSummary(m.text, parent: session.chatState.continuedFrom) : m.text
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let role = m.role?.trimmingCharacters(in: .whitespacesAndNewlines)
            rows.append(Message(author: user ? .user : .assistant, text: text, model: user ? nil : m.agent,
                                provider: user ? nil : m.provider, role: user || role == "" ? nil : role))
        }
        messages = rows
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard !messages.isEmpty else { throw ShareError.empty }
        guard messages.count <= 5000, title.unicodeScalars.count <= 512 else { throw ShareError.size }
        func valid(_ text: String, _ limit: Int = .max) -> Bool {
            !text.contains("\0") && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && text.unicodeScalars.count <= limit
        }
        guard valid(title), messages.allSatisfy({ row in
            valid(row.text) && (row.author == .user || (valid(row.model ?? "", 128) &&
                row.provider != nil && (row.role.map { valid($0, 64) } ?? true)))
        }) else { throw ShareError.invalid }
        let data = try encoder.encode(self)
        guard data.count <= 2 * 1024 * 1024 else { throw ShareError.size }
        return data
    }
}

enum ShareError: Error {
    case empty, size, configuration, storage, missingKey, index, invalid, throttled, unavailable, revoked, conflict
}

private func shareBase64(_ bytes: Data) -> String {
    bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

/// A separately generated management secret for each snapshot. Only its digest is public.
struct ShareOwner: Codable {
    let origin: URL
    let token: String
    var publicID: String { shareBase64(Data(SHA256.hash(data: Data(token.utf8)))) }
    var publicURL: URL { origin.appending(path: "s").appending(path: publicID) }

    init(origin: URL) throws {
        guard Self.validOrigin(origin.absoluteString) != nil else { throw ShareError.configuration }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw ShareError.storage }
        self.origin = origin
        token = shareBase64(Data(bytes))
    }

    static func validOrigin(_ string: String) -> URL? {
        guard let c = URLComponents(string: string), let host = c.host, !host.isEmpty,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              c.path.isEmpty || c.path == "/",
              c.scheme == "https" || (c.scheme == "http" && ["127.0.0.1", "localhost", "[::1]"].contains(host)) else { return nil }
        return c.url
    }

    static var configuredOrigin: URL? {
        let address = Bundle.main.object(forInfoDictionaryKey: "MeldrynShareOrigin") as? String
        return address.flatMap(validOrigin)
    }
}

protocol ShareVault {
    func read(_ id: UUID) throws -> ShareOwner?
    func save(_ owner: ShareOwner, for id: UUID) throws
    func remove(_ id: UUID) throws
}

struct KeychainShareVault: ShareVault {
    private func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Meldryn shared chats",
         kSecAttrAccount as String: id.uuidString,
         kSecAttrSynchronizable as String: false]
    }

    func read(_ id: UUID) throws -> ShareOwner? {
        var attributes = query(id)
        attributes[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let owner = try? JSONDecoder().decode(ShareOwner.self, from: data),
              ShareOwner.validOrigin(owner.origin.absoluteString) != nil,
              owner.token.range(of: #"^[a-zA-Z0-9_-]{43}$"#, options: .regularExpression) != nil else { throw ShareError.storage }
        return owner
    }

    func save(_ owner: ShareOwner, for id: UUID) throws {
        var attributes = query(id)
        attributes[kSecValueData as String] = try JSONEncoder().encode(owner)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw ShareError.storage }
    }

    func remove(_ id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ShareError.storage }
    }
}

struct ShareInfo: Decodable {
    let id: String
    let title: String
    let count: Int
}

protocol ShareRemote {
    func create(_ owner: ShareOwner, data: Data) async throws -> ShareInfo
    func current(_ owner: ShareOwner) async throws -> ShareInfo?
    func revoke(_ owner: ShareOwner) async throws
}

private final class RefuseShareRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct ShareService: ShareRemote {
    private static let client: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCredentialStorage = nil
        c.timeoutIntervalForRequest = 12
        c.timeoutIntervalForResource = 25
        return URLSession(configuration: c, delegate: RefuseShareRedirects(), delegateQueue: nil)
    }()

    private func request(_ owner: ShareOwner, method: String, body: Data? = nil) async throws -> ShareInfo? {
        let endpoint = method == "POST" ? "api/shares" : "api/shares/current"
        var request = URLRequest(url: owner.origin.appending(path: endpoint), cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.setValue("Bearer " + owner.token, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await Self.client.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw ShareError.unavailable }
        return try Self.result(response, data: data, method: method, owner: owner)
    }

    static func result(_ response: HTTPURLResponse, data: Data, method: String, owner: ShareOwner) throws -> ShareInfo? {
        switch response.statusCode {
        case 204 where method == "DELETE":
            guard response.value(forHTTPHeaderField: "X-Meldryn-Revoked") == owner.publicID else { throw ShareError.unavailable }
            return nil
        case 404, 410:
            // A proxy's 404/410 is not proof that this specific snapshot is gone.
            guard let state = try? JSONDecoder().decode([String: String].self, from: data),
                  state["id"] == owner.publicID else { throw ShareError.unavailable }
            if response.statusCode == 410, state["state"] == "revoked" { throw ShareError.revoked }
            guard method == "GET", response.statusCode == 404, state["state"] == "missing" else { throw ShareError.unavailable }
            return nil
        case 409: throw ShareError.conflict
        case 413: throw ShareError.size
        case 400, 422: throw ShareError.invalid
        case 429: throw ShareError.throttled
        case 200, 201:
            guard method != "DELETE", let info = try? JSONDecoder().decode(ShareInfo.self, from: data),
                  info.id == owner.publicID, !info.title.isEmpty, info.count > 0 else { throw ShareError.unavailable }
            return info
        default: throw ShareError.unavailable
        }
    }

    func create(_ owner: ShareOwner, data: Data) async throws -> ShareInfo {
        guard let info = try await request(owner, method: "POST", body: data) else { throw ShareError.unavailable }
        return info
    }

    func current(_ owner: ShareOwner) async throws -> ShareInfo? {
        try await request(owner, method: "GET")
    }

    func revoke(_ owner: ShareOwner) async throws {
        _ = try await request(owner, method: "DELETE")
    }
}
