import Security
import SwiftUI

/// One of your bots in the Grok Bot app that Meldryn can message. Its key is kept apart, in the Keychain.
struct GrokBot: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var url: URL
}

/// Why a message didn't get through. Says nothing about the address or the key, so it's safe to show a model.
enum GrokBotError: LocalizedError, Equatable {
    case empty, removed, noKey, address
    case wrongKey, tooMany, notFound, tooLong, redirected, refused(Int)
    case offline, unsure

    var errorDescription: String? {
        switch self {
        case .empty: "There was no message to send."
        case .removed: "That bot isn’t in Meldryn’s settings anymore."
        case .noKey: "This bot’s key couldn’t be read from the Keychain. Remove the bot in Settings and add it again."
        case .address: "This bot’s address isn’t a Grok Bot one, so nothing was sent. Remove the bot in Settings and add it again."
        case .wrongKey: "Wrong key. Copy the routine’s current key in Grok Bot, then remove the bot in Settings and add it again."
        case .tooMany: "Too many runs this hour, so this one didn’t start. Try again later."
        case .notFound: "Grok Bot has no routine at this address. It may have been deleted."
        case .tooLong: "The message is too long for Grok Bot. Send a shorter one."
        case .redirected: "Grok Bot’s address pointed somewhere else, so Meldryn stopped to keep the key safe. Copy the routine’s address again."
        case .refused(let code): "Grok Bot didn’t start a run (code \(code)). Check that the routine isn’t paused."
        case .offline: "Couldn’t reach Grok Bot, so nothing was sent. Check your internet connection."
        case .unsure: "Grok Bot didn’t answer. The message may have arrived, so check the bot’s chat before sending it again."
        }
    }
}

/// Sends messages to Grok Bot routines that start from a webhook (docs.grok.com/grok-bot/routine-triggers).
/// One way: a success means the routine took the message, and the bot's answer stays in Grok Bot.
@Observable final class GrokBots {
    static let shared = GrokBots()
    private(set) var all: [GrokBot] = []

    @ObservationIgnored private let file: URL
    @ObservationIgnored private let keys: any BotKeys
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let allowed: (URL) -> Bool

    init(file: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Harness/grokbots.json"),
         keys: any BotKeys = BotKeychain(), session: URLSession = GrokBots.quiet, allowed: @escaping (URL) -> Bool = GrokBots.official) {
        self.file = file; self.keys = keys; self.session = session; self.allowed = allowed
        all = Store.shared.read([GrokBot].self, from: file) ?? []
    }

    /// Keeps nothing on disk: no cache, cookies or saved sign-ins.
    static let quiet: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil; c.httpCookieStorage = nil; c.urlCredentialStorage = nil
        c.timeoutIntervalForRequest = 30; c.timeoutIntervalForResource = 60
        return URLSession(configuration: c)
    }()

    /// The docs name *.cursor.sh as Grok Bot's API (docs.grok.com/grok-bot/proxies). Their other domains
    /// include people's hosted computers, so the key never goes there.
    static func official(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return host.hasSuffix(".cursor.sh") && (url.port ?? 443) == 443
    }

    // MARK: The list

    /// Nil when saved, otherwise why not.
    func add(name: String, url: String, key: String) -> String? {
        let name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !name.isEmpty else { return "Give the bot a name." }
        guard name.count <= 60 else { return "Use a shorter name, up to 60 characters." }
        guard !all.contains(where: { Self.plain($0.name) == Self.plain(name) }) else { return "You already have a bot called \(name)." }

        // Grok Bot can also copy the whole "Authorization: Bearer <key>" header, so take the key out of it.
        var words = key.split(whereSeparator: \.isWhitespace).map(String.init)
        for lead in ["authorization:", "bearer"] where words.first?.lowercased() == lead { words.removeFirst() }
        let key = words.joined(separator: " ")
        guard let address = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)), address.host != nil else { return "Paste the webhook address from Grok Bot." }
        guard address.user == nil, address.password == nil, address.fragment == nil, allowed(address) else {
            return "That isn’t a Grok Bot webhook address. It starts with https:// and is on cursor.sh."
        }
        guard !key.isEmpty else { return "Paste the key from Grok Bot." }
        guard key.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else { return "That key has spaces or odd characters in it. Copy it again from Grok Bot." }
        // The address is saved in a plain file, so the key can't be part of it.
        var plain = address.absoluteString
        while true {
            guard !plain.contains(key), !name.contains(key) else { return "Keep the key out of the bot’s name and address." }
            guard let decoded = plain.removingPercentEncoding else { return "Paste the original webhook address from Grok Bot." }
            if decoded == plain { break }
            plain = decoded
        }

        let bot = GrokBot(id: UUID(), name: name, url: address)
        guard keys.saveKey(key, for: bot.id) else { return "The key couldn’t be saved in your Keychain. Unlock it and try again." }
        all.append(bot); Store.shared.save(all, to: file)
        return nil
    }

    func remove(_ id: UUID) {
        keys.remove(id)
        all.removeAll { $0.id == id }; Store.shared.save(all, to: file)
    }

    /// "my inbox bot" finds "Inbox". Nil when two bots fit equally well, so a message never goes to a guess.
    func find(_ name: String) -> GrokBot? {
        let want = Self.plain(name)
        guard !want.isEmpty else { return nil }
        if let b = all.first(where: { Self.plain($0.name) == want }) { return b }
        let core = Self.core(name)
        guard !core.isEmpty else { return nil }
        let same = all.filter { Self.core($0.name) == core }
        if !same.isEmpty { return same.count == 1 ? same[0] : nil }
        let near = all.filter { let c = Self.core($0.name); return core.allSatisfy { w in c.contains { $0.hasPrefix(w) } } }
        return near.count == 1 ? near[0] : nil
    }
    private static func plain(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).filter { !$0.isWhitespace && !$0.isPunctuation }
    }
    private static func core(_ s: String) -> [String] {
        s.split { $0.isWhitespace || "-_".contains($0) }.map { plain(String($0)) }
            .filter { !$0.isEmpty && !["my", "the", "grok", "bot"].contains($0) }
    }

    // MARK: Sending

    /// Sends once and never tries again by itself: a second try could run the bot twice.
    func send(_ text: String, to bot: GrokBot, from: String, done: @escaping (Result<Void, Error>) -> Void) {
        func finish(_ e: GrokBotError?) { DispatchQueue.main.async { done(e.map { .failure($0) } ?? .success(())) } }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return finish(.empty) }
        // The saved bot, not the one passed in, so the key only ever goes to the address it was added with.
        guard let bot = all.first(where: { $0.id == bot.id }) else { return finish(.removed) }
        guard allowed(bot.url) else { return finish(.address) }
        guard let body = try? JSONSerialization.data(withJSONObject: ["from": from, "message": text]) else { return finish(.empty) }
        // The Keychain may stop to ask you something, so it's read off the main thread.
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            guard let key = keys.readKey(bot.id) else { return finish(.noKey) }
            var r = URLRequest(url: bot.url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
            r.httpMethod = "POST"; r.httpBody = body; r.httpShouldHandleCookies = false
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let once = Once()
            let task = session.dataTask(with: r) { data, response, error in
                finish(once.refusedKey ? .wrongKey : Self.problem((response as? HTTPURLResponse)?.statusCode, data, error))
            }
            task.delegate = once
            task.resume()
        }
    }

    /// Only 200 means the routine took it; the docs say any other answer started nothing.
    private static func problem(_ code: Int?, _ data: Data?, _ error: Error?) -> GrokBotError? {
        guard let code else {
            switch (error as? URLError)?.code {
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed,
                 .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid, .appTransportSecurityRequiresSecureConnection: return .offline
            default: return .unsure
            }
        }
        if code == 200 { return nil }
        if code == 429 || data.map({ String(decoding: $0.prefix(4096), as: UTF8.self).localizedCaseInsensitiveContains("rate limit exceeded") }) == true { return .tooMany }
        switch code {
        case 300..<400: return .redirected
        case 401, 403: return .wrongKey
        case 404, 410: return .notFound
        case 413: return .tooLong
        default: return .refused(code)
        }
    }

    /// Keeps it to one request, to one address. Redirects aren't followed, so the key can't be carried elsewhere,
    /// and a "sign in" answer (401) ends it, because macOS would otherwise send the message a second time.
    private final class Once: NSObject, URLSessionTaskDelegate {
        private(set) var refusedKey = false
        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let space = challenge.protectionSpace
            // Certificates and a company proxy's own sign-in stay with macOS.
            if space.isProxy() || [NSURLAuthenticationMethodServerTrust, NSURLAuthenticationMethodClientCertificate].contains(space.authenticationMethod) {
                return completionHandler(.performDefaultHandling, nil)
            }
            refusedKey = true
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }

    // MARK: Keys, in the Keychain only

}

protocol BotKeys {
    func saveKey(_ key: String, for id: UUID) -> Bool
    func readKey(_ id: UUID) -> String?
    func remove(_ id: UUID)
}

struct BotKeychain: BotKeys {
    func remove(_ id: UUID) { SecItemDelete(item(id) as CFDictionary) }

    private func item(_ id: UUID) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "Meldryn Grok bots", kSecAttrAccount: id.uuidString]
    }
    func saveKey(_ key: String, for id: UUID) -> Bool {
        var q = item(id)
        q[kSecValueData] = Data(key.utf8); q[kSecAttrLabel] = "Meldryn: Grok bot key"
        q[kSecAttrSynchronizable] = false
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
    func readKey(_ id: UUID) -> String? {
        var q = item(id), out: CFTypeRef?
        q[kSecReturnData] = true; q[kSecMatchLimit] = kSecMatchLimitOne
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

/// Settings: the bots Meldryn can message, and adding one.
struct GrokBotsCard: View {
    private let bots: GrokBots
    @StateObject private var adding: Box<Bool>
    @StateObject private var name = Box("")
    @StateObject private var address = Box("")
    @StateObject private var key = Box("")
    @StateObject private var problem = Box<String?>(nil)
    @StateObject private var confirm = Box<GrokBot?>(nil)

    init(bots: GrokBots = .shared, adding: Bool = false) {
        self.bots = bots
        _adding = StateObject(wrappedValue: Box(adding))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Grok Bot").font(Fonts.smallStrong).foregroundStyle(Palette.text2)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(bots.all) { b in
                    row(b)
                    line
                }
                if adding.value { form } else {
                    HStack(spacing: 12) {
                        Text(bots.all.isEmpty ? "Add a bot to send it messages." : "Plan only blocks sends. Full access sends without asking. Other modes ask each time.")
                            .font(Fonts.small).foregroundStyle(Palette.text2)
                        Spacer(minLength: 12)
                        SecondaryButton(label: "Add a bot", icon: "plus") { adding.value = true }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }
            }
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
            Text("Meldryn only sends. Answers arrive in Grok Bot, not here.").font(Fonts.small).foregroundStyle(Palette.text3)
        }
        .onDisappear(perform: clear)
        .confirmationDialog("Remove \(confirm.value?.name ?? "")?", isPresented: .init(get: { confirm.value != nil }, set: { if !$0 { confirm.value = nil } })) {
            Button("Remove", role: .destructive) { if let b = confirm.value { bots.remove(b.id) } }
        } message: {
            Text("Meldryn forgets its address and key. The bot stays in Grok Bot.")
        }
    }

    private var line: some View { Rectangle().fill(Palette.border).frame(height: 1) }

    private func row(_ b: GrokBot) -> some View {
        HStack(spacing: 12) {
            Avatar(provider: .grok, size: 28)
            VStack(alignment: .leading, spacing: 0) {
                Text(b.name).font(Fonts.smallStrong).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.tail)
                Text("Key saved in your Keychain").font(Fonts.small).foregroundStyle(Palette.text2)
            }
            Spacer(minLength: 12)
            GhostButton(label: "Remove") { confirm.value = b }.accessibilityLabel("Remove \(b.name)")
        }
        .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 12)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("In Grok Bot, ask the bot for a routine started by a webhook. Then open the routine and copy its address and key.")
                .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
            field("Name") { TextField("", text: $name.value, prompt: hint("Inbox helper")) }
            field("Webhook address") { TextField("", text: $address.value, prompt: hint("https://")) }
            field("Key") { SecureField("", text: $key.value, prompt: hint("Paste the key")) }
            if let p = problem.value {
                Text(p).font(Fonts.small).foregroundStyle(Palette.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer()
                SecondaryButton(label: "Cancel", action: clear)
                PrimaryButton(label: "Add", action: save)
            }
        }
        .padding(16)
        .onExitCommand(perform: clear)
    }

    private func hint(_ s: String) -> Text { Text(s).foregroundStyle(Palette.text3) }

    private func field(_ label: String, @ViewBuilder _ input: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Fonts.small).foregroundStyle(Palette.text2)
            input()
                .textFieldStyle(.plain).font(Fonts.small).foregroundStyle(Palette.text)
                .autocorrectionDisabled().accessibilityLabel(label)
                .onSubmit(save)
                .padding(.horizontal, 12).frame(height: 32)
                .background(Palette.bg, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.borderStrong))
        }
    }

    private func save() {
        problem.value = bots.add(name: name.value, url: address.value, key: key.value)
        if problem.value == nil { clear() }
    }
    /// The key doesn't stay in the form once you're done with it.
    private func clear() {
        name.value = ""; address.value = ""; key.value = ""; problem.value = nil; adding.value = false
    }
}
