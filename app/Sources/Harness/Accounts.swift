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
    }

    private(set) var byProvider: [Provider: Account] = [:]
    private(set) var loading = false

    func refresh() {
        guard !loading else { return }
        loading = true
        DispatchQueue.global(qos: .utility).async {
            let result: [Provider: Account] = [.claude: Self.claude(), .openai: Self.codex(), .grok: Self.grok()]
            DispatchQueue.main.async { self.byProvider = result; self.loading = false }
        }
    }

    var connectedCount: Int { byProvider.values.filter(\.signedIn).count }

    // MARK: Sign in and out, done by each tool in Terminal so its own browser sign-in works.

    func signIn(_ p: Provider) { Self.runInTerminal(Self.command(p, "login")) }
    func signOut(_ p: Provider) {
        DispatchQueue.global(qos: .utility).async {
            let parts = Self.command(p, "logout").split(separator: " ").map(String.init)
            _ = Self.run(parts[0], Array(parts.dropFirst()))
            DispatchQueue.main.async { self.refresh() }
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
    private static func runInTerminal(_ line: String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("harness-signin.command")
        let path = searchPath.joined(separator: ":")
        let script = "#!/bin/zsh\nexport PATH=\"\(path):$PATH\"\n\(line)\necho\necho 'Done. You can close this window and go back to Meldryn.'\n"
        try? script.write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        NSWorkspace.shared.open(url)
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

    private static func codex() -> Account {
        guard which("codex") != nil else { return Account(signedIn: false, tool: "Codex", installed: false) }
        let status = run("codex", ["login", "status"]) ?? ""
        var a = Account(signedIn: status.localizedCaseInsensitiveContains("logged in"), tool: "Codex")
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
        let entry = json("~/.grok/auth.json")?.values.compactMap { $0 as? [String: Any] }.first
        return Account(signedIn: entry != nil, email: entry?["email"] as? String, tool: "Grok Build")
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

    static let searchPath = ["~/.local/bin", "~/.grok/bin", "/opt/homebrew/bin", "/usr/local/bin"].map { ($0 as NSString).expandingTildeInPath }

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
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}
