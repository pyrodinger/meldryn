import AppKit
import Foundation
import Observation

/// Who is signed in to each company's tool. Harness never holds passwords:
/// it reads what each tool reports and hands sign-in and sign-out back to that tool.
@Observable
final class Accounts {
    static let shared = Accounts()

    struct Account: Equatable {
        var signedIn: Bool
        var email: String?
        var plan: String?
        var tool: String          // the command-line tool that holds the sign-in
        var installed = true

        var signedOut: Account { Account(signedIn: false, tool: tool, installed: installed) }
    }

    private(set) var byProvider: [Provider: Account] = [:]
    private(set) var loading = false

    var addingAccount = false
    private var refreshAgain = false
    private var rejected: Set<Provider> = []
    var connected: [Provider] { ModelPreferences.providers.filter { byProvider[$0]?.signedIn == true } }

    init(snapshot: [Provider: Account]) { byProvider = snapshot }

    private init() {
        guard ProcessInfo.processInfo.environment["HARNESS_NO_LIMITS"] == nil,
              !CommandLine.arguments.contains("--wake") else { return }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.byProvider.isEmpty else { return }
            self.refresh()
        }
    }

    func refresh() {
        guard !loading else { refreshAgain = true; return }
        loading = true
        DispatchQueue.global(qos: .utility).async {
            let result: [Provider: Account] = [.claude: Self.claude(), .openai: Self.codex(), .grok: Self.grok()]
            DispatchQueue.main.async {
                self.loading = false
                if self.refreshAgain {
                    self.refreshAgain = false
                    self.refresh()
                    return
                }
                self.apply(result, readLimits: AppModel.shared.readLimits)
            }
        }
    }

    // A stale token can still look signed in to the local tool. Only retry on an
    // independent account check, keeping the identity hidden until it succeeds.
    func reject(_ p: Provider) {
        rejected.insert(p)
        byProvider[p] = byProvider[p]?.signedOut
    }

    // The normal usage timer skips hidden accounts. Recheck the local sign-in first
    // so we never request billing for someone who has actually logged out.
    var needsGrokRecheck: Bool { rejected.contains(.grok) && !loading }

    func apply(_ result: [Provider: Account], readLimits: (Provider, @escaping (LimitRead) -> Void) -> Void) {
        let model = AppModel.shared
        for (p, current) in result {
            if rejected.contains(p) {
                model.resetUsage(for: p)
                byProvider[p] = current.signedOut
                guard current.signedIn else {
                    if p == .grok { rejected.remove(p) }
                    continue
                }
                readLimits(p) { read in
                    guard case .known = read else { return }
                    self.rejected.remove(p)
                    self.byProvider[p] = current
                    model.took(read, for: p, accounts: self)
                }
            } else {
                if byProvider[p] != current { model.resetUsage(for: p, firstLook: byProvider[p] == nil) }
                byProvider[p] = current
            }
        }
    }

    var connectedCount: Int { byProvider.values.filter(\.signedIn).count }

    // MARK: Sign in and out, done by each tool in Terminal so its own browser sign-in works.

    @MainActor func signIn(_ p: Provider) {
        if byProvider[p]?.signedIn == true { AppModel.shared.resetUsage(for: p) }
        Self.runInTerminal(Self.command(p, "login"))
    }
    func signOut(_ p: Provider) {
        DispatchQueue.global(qos: .utility).async {
            let parts = Self.command(p, "logout").split(separator: " ").map(String.init)
            let succeeded = Self.run(parts[0], Array(parts.dropFirst())) != nil
            DispatchQueue.main.async {
                if succeeded {
                    AppModel.shared.resetUsage(for: p)
                } else {
                    AppModel.shared.banner = "Couldn’t confirm sign-out from \(p.tool). Check Settings → Accounts."
                }
                self.refresh()
            }
        }
    }

    private static func command(_ p: Provider, _ verb: String) -> String {
        switch p {
        case .claude: "claude auth \(verb)"
        case .openai: "codex \(verb)"
        case .grok: "grok \(verb)"
        }
    }

    /// Opens Terminal with the tool's own sign-in. A .command file is the plain macOS way to do that.
    @MainActor private static func runInTerminal(_ line: String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("meldryn-signin-\(UUID().uuidString).command")
        let path = searchPath.joined(separator: ":").replacingOccurrences(of: "'", with: "'\\''")
        let script = """
        #!/bin/zsh
        export PATH='\(path)':"$PATH"
        if \(line); then
            echo 'Done. You can close this window and go back to Meldryn.'
        else
            echo 'Sign-in did not finish. Return to Meldryn to try again.'
        fi
        """
        guard (try? script.write(to: url, atomically: true, encoding: .utf8)) != nil,
              (try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)) != nil,
              NSWorkspace.shared.open(url) else {
            let alert = NSAlert()
            alert.messageText = "Couldn’t open Terminal"
            alert.informativeText = "Run " + line + " in Terminal, then check again."
            alert.runModal()
            return
        }
    }

    // MARK: Reading each tool's state

    private static func claude() -> Account {
        guard let out = run("claude", ["auth", "status"]),
              let d = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any] else {
            return Account(signedIn: false, tool: "Claude Code", installed: which("claude") != nil)
        }
        let tier = (d["planTier"] as? String ?? d["subscriptionType"] as? String)
        return Account(signedIn: d["loggedIn"] as? Bool ?? false, email: d["email"] as? String,
                       plan: tier.map(planName), tool: "Claude Code")
    }

    static func codexSignedIn(_ status: String) -> Bool {
        status.range(of: #"(?im)^\s*logged in(?:\s|$)"#, options: .regularExpression) != nil
    }

    private static func codex() -> Account {
        guard which("codex") != nil else { return Account(signedIn: false, tool: "Codex", installed: false) }
        let status = run("codex", ["login", "status"]) ?? ""
        var a = Account(signedIn: codexSignedIn(status), tool: "Codex")
        guard a.signedIn else { return a }
        // The sign-in file carries an ID token; its public claims name the account and plan.
        if let d = json("~/.codex/auth.json"), let token = (d["tokens"] as? [String: Any])?["id_token"] as? String,
           let claims = jwtClaims(token) {
            a.email = claims["email"] as? String
            a.plan = ((claims["https://api.openai.com/auth"] as? [String: Any])?["chatgpt_plan_type"] as? String).map(planName)
        }
        return a
    }

    private static func grok() -> Account {
        guard which("grok") != nil else { return Account(signedIn: false, tool: "Grok Build", installed: false) }
        let entries = json("~/.grok/auth.json")?.values.compactMap { $0 as? [String: Any] } ?? []
        return grokAccount(entries)
    }

    static func grokAccount(_ entries: [[String: Any]]) -> Account {
        let active = entries.first { entry in
            if (entry["loggedIn"] as? Bool) == false || (entry["signedIn"] as? Bool) == false { return false }
            if (entry["loggedIn"] as? Bool) == true || (entry["signedIn"] as? Bool) == true { return true }
            return ["accessToken", "access_token", "refreshToken", "refresh_token"].contains { field in
                guard let value = entry[field] as? String else { return false }
                return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
        return Account(signedIn: active != nil, email: active?["email"] as? String, tool: "Grok Build")
    }

    private static func planName(_ raw: String) -> String {
        raw.replacingOccurrences(of: "_", with: " ").split(separator: " ").map { w in
            w.first!.isNumber ? String(w) : w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }

    private static func json(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: (path as NSString).expandingTildeInPath) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func jwtClaims(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".")
        guard parts.count > 1 else { return nil }
        var b = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        b += String(repeating: "=", count: (4 - b.count % 4) % 4)
        guard let data = Data(base64Encoded: b) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static let searchPath = ["~/.local/bin", "~/.grok/bin", "/opt/homebrew/bin", "/usr/local/bin", "~/.codex/bin", "~/.claude/local"].map { ($0 as NSString).expandingTildeInPath }

    private static func which(_ tool: String) -> String? {
        searchPath.map { "\($0)/\(tool)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func run(_ tool: String, _ args: [String]) -> String? {
        guard let exe = which(tool) else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (searchPath + [env["PATH"] ?? "/usr/bin:/bin"]).joined(separator: ":")
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe   // some tools print status on stderr
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let deadline = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 12, execute: deadline)
        defer { deadline.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
