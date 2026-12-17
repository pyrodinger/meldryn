import Foundation

enum ModelPreferences {
    static let providers: [Provider] = [.openai, .claude, .grok]
    private static var defaults: UserDefaults { .standard }
    static var followLast: Bool {
        get { defaults.object(forKey: "followLast") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "followLast") }
    }
    static var last: String? {
        get { defaults.string(forKey: "lastChatModel") }
        set { defaults.set(newValue, forKey: "lastChatModel") }
    }
    static func preferred(_ p: Provider) -> String? { defaults.string(forKey: "preferred." + p.rawValue) }
    static func setPreferred(_ model: String?, for p: Provider) {
        defaults.set(model, forKey: "preferred." + p.rawValue)
    }
    static func effort(_ p: Provider) -> String {
        defaults.string(forKey: "effort." + p.rawValue) ?? defaults.string(forKey: "defaultEffort") ?? "medium"
    }
    static func setEffort(_ effort: String, for p: Provider) { defaults.set(effort, forKey: "effort." + p.rawValue) }

    private static func rank(_ id: String, provider: Provider) -> [Int]? {
        if provider == .claude {
            return ModelChoice.claude.firstIndex { $0.id == id }.map { [-$0] }
        }
        let parts = id.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts[0] == (provider == .openai ? "gpt" : "grok") else { return nil }
        let digits = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(digits.count), digits.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return nil }
        var version = digits.compactMap { Int($0) }
        guard version.count == digits.count else { return nil }
        while version.count < 3 { version.append(0) }
        let variant = parts.dropFirst(2).contains { ["mini", "nano", "fast"].contains($0) }
        return version + [variant ? 0 : 1]
    }

    static func ranked(_ models: [ModelChoice], provider: Provider) -> [ModelChoice] {
        models.sorted {
            (rank($1.id, provider: provider) ?? []).lexicographicallyPrecedes(rank($0.id, provider: provider) ?? [])
        }
    }

    static func latest(in choices: [ModelChoice], provider p: Provider) -> ModelChoice? {
        guard choices.allSatisfy({ rank($0.id, provider: p) != nil }) else { return nil }
        return ranked(choices, provider: p).first
    }

    static func resolve(in choices: [ModelChoice], provider p: Provider, named: String? = nil,
                        pinned: String? = nil, fresh: Bool = true) -> String? {
        guard named != nil || fresh else { return nil }
        if let id = named ?? pinned {
            return choices.first { $0.id == id && Provider.of(id) == p }?.id
        }
        return latest(in: choices, provider: p)?.id
    }

    static func options(_ p: Provider) -> [ModelChoice] {
        if p != .claude, ModelChoice.catalogRows(p)?.isEmpty == true { return [] }
        return ranked(ModelChoice.list(for: p), provider: p)
    }

    static func resolved(_ p: Provider, named: String? = nil) -> String? {
        resolve(in: options(p), provider: p, named: named, pinned: preferred(p), fresh: isCurrent(p))
    }

    private static var accounts: [Provider: Accounts.Account] = [:]
    private static var generations: [Provider: Int] = [:]
    private static var received: [Provider: Date] = [:]
    static func generation(_ p: Provider) -> Int { generations[p, default: 0] }

    static func refresh(_ current: [Provider: Accounts.Account]) {
        for p in [Provider.openai, .grok] where current[p] != accounts[p] {
            generations[p, default: 0] += 1
            received[p] = nil
            if p == .openai { CodexEngine.cancelCatalogRefresh() }
            defaults.removeObject(forKey: ModelChoice.catalogKey(p))
        }
        accounts = current
        if current[.openai]?.signedIn == true { CodexEngine.refreshCatalog() }
        // Grok Build reports availableModels on session open. Opening a picker must
        // not create an extra Grok session. Use the maintained list until then.
    }

    private static func isCurrent(_ p: Provider) -> Bool {
        if p == .claude { return true }
        if let date = received[p] { return Date().timeIntervalSince(date) < 3600 }
        return defaults.data(forKey: ModelChoice.catalogKey(p)) == nil
    }

    static func update(_ rows: [[String]], for p: Provider, generation: Int) {
        guard generation == self.generation(p), p != .claude,
              let data = try? JSONEncoder().encode(rows) else { return }
        received[p] = Date()
        defaults.set(data, forKey: ModelChoice.catalogKey(p))
    }

    static func supportedEffort(_ id: String, requested: String? = nil) -> String {
        let levels = ModelChoice.efforts(for: id).map(\.0)
        if let requested, levels.contains(requested) { return requested }
        return supportedEffort(effort(Provider.of(id)), levels: levels)
    }
    static func supportedEffort(_ requested: String, levels: [String]) -> String {
        if levels.contains(requested) { return requested }
        return levels.contains("medium") ? "medium" : levels.first ?? "medium"
    }
    static func newChat(fixed: String, accounts: [Provider: Accounts.Account]) -> (String, String?) {
        let connected = providers.filter { accounts[$0]?.signedIn == true }
        let requested = (followLast ? last : nil) ?? fixed
        let provider = Provider.of(requested)
        if connected.isEmpty { return (requested, nil) }
        if connected.contains(provider), options(provider).contains(where: { $0.id == requested }) {
            return (requested, nil)
        }
        let p = connected.contains(provider) ? provider : connected[0]
        let replacement = resolved(p) ?? options(p).first?.id ?? requested
        return (replacement, "Using " + ModelChoice.short(replacement) + " because " + ModelChoice.short(requested) + " is unavailable.")
    }
}
