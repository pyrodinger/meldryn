import Foundation

@MainActor
func settingsParity() {
    check("Settings · unsupported API key limits",
          Limits.refusal("Rate limits unavailable with API key") != .signedOut &&
          Limits.refusal("Invalid API key") == .signedOut,
          "Unsupported quotas do not revoke a signed-in account")
    check("Settings · signed-in status",
          Accounts.codexSignedIn("Logged in using ChatGPT\n") && Accounts.codexSignedIn("warning\nLogged in\n") &&
            !Accounts.codexSignedIn("Not logged in\n") && !Accounts.codexSignedIn("Unable to check if logged in"),
          "An unsigned account never appears in plan usage")
    check("Settings · empty account records",
          !Accounts.grokAccount([[:], ["email": "old@example.invalid"], ["accessToken": "  "],
                                 ["loggedIn": false, "signedIn": true], ["signedIn": false, "refresh_token": "old"]]).signedIn,
          "An email, blank token or explicitly signed-out record cannot show a plan")
    check("Settings · signed-in Grok records",
          ["signedIn", "loggedIn"].allSatisfy { Accounts.grokAccount([[$0: true]]).signedIn } &&
          ["accessToken", "access_token", "refreshToken", "refresh_token"].allSatisfy {
              Accounts.grokAccount([["email": "old@example.invalid"], [$0: "synthetic", "email": "new@example.invalid"]]).email == "new@example.invalid"
          }, "A positive status or nonempty token selects only its own identity")
    do {
        let app = AppModel.shared
        let saved = (app.grokUsage, app.limitReads[.grok], UserDefaults.standard.data(forKey: "grokUsage"))
        defer {
            app.grokUsage = saved.0
            app.limitReads[.grok] = saved.1
            UserDefaults.standard.set(saved.2, forKey: "grokUsage")
        }
        let account = Accounts.Account(signedIn: true, email: "test@example.invalid", plan: "Test", tool: "Grok Build")
        let accounts = Accounts(snapshot: [.grok: account])
        let usage = Usage(fiveHour: nil, weekly: 0.2, fiveHourResets: nil, weeklyResets: Date().addingTimeInterval(90000), at: Date())
        app.took(.known(usage), for: .grok, accounts: accounts)
        app.took(.signedOut, for: .grok, accounts: accounts)
        app.took(.known(usage), for: .grok, accounts: accounts)
        check("Settings · usage revoked", accounts.connected.isEmpty && accounts.byProvider[.grok] == account.signedOut &&
              app.grokUsage == nil && UserDefaults.standard.data(forKey: "grokUsage") == nil && app.limitReads[.grok] == .signedOut,
              "A sign-out clears identity and usage, including late updates")
        var checks = 0
        accounts.apply([.grok: account]) { _, finish in checks += 1; finish(.signedOut) }
        check("Settings · stale credentials", checks == 1 && accounts.connected.isEmpty && app.grokUsage == nil && accounts.needsGrokRecheck,
              "A stale sign-in cannot reappear or start a refresh loop")
        accounts.apply([.grok: account]) { _, finish in checks += 1; finish(.known(usage)) }
        check("Settings · verified reauthentication", checks == 2 && accounts.byProvider[.grok] == account && app.grokUsage == usage && !accounts.needsGrokRecheck,
              "A successful check restores the signed-in account and current usage")
        app.took(.signedOut, for: .grok, accounts: accounts)
        accounts.apply([.grok: account.signedOut]) { _, _ in checks += 1 }
        check("Settings · confirmed Grok logout", checks == 2 && accounts.connected.isEmpty && !accounts.needsGrokRecheck,
              "No billing request or further automatic recheck after local logout")
    }
    let suite = "Meldryn.SettingsParity.\(UUID().uuidString)"
    if let prefs = UserDefaults(suiteName: suite) {
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set("Local only", forKey: "profileDisplayName")
        prefs.set("Keep replies short.", forKey: "instructions")
        check("Settings · profile privacy", UserProfile.instructions(prefs) == "Keep replies short.",
              "Local name stays off the model prompt")
        prefs.set("Lee", forKey: "profileCallMe")
        let preference = "My preferred name is Lee. Omit it unless I ask or it’s needed for clarity."
        check("Settings · preferred address", UserProfile.instructions(prefs) == "Keep replies short.\n" + preference,
              "Keep the chosen name available without requesting routine greetings")
        prefs.set("  \n", forKey: "profileCallMe")
        check("Settings · blank preferred name", UserProfile.instructions(prefs) == "Keep replies short.",
              "A blank name adds no instruction")
    } else { check("Settings · profile preferences", false, "Could not make isolated defaults") }

    check("Settings · zoom bounds",
          ReadingPreferences.clamped(0.4) == 0.8 && ReadingPreferences.clamped(2.0) == 1.6 &&
            ReadingPreferences.clamped(1.2) == 1.2 && ReadingPreferences.clamped(.nan) == 1,
          "Readable chat text across menu and Settings controls")

    do {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let project = root.appendingPathComponent("project", isDirectory: true)
        let other = root.appendingPathComponent("other", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: project.appendingPathComponent("link"), withDestinationURL: other)
        func approval(_ cwd: String?) -> Approval? {
            var input = ["command": "npm run test:checkout"]
            input["cwd"] = cwd
            let request: [String: Any] = ["subtype": "can_use_tool", "tool_name": "Bash", "input": input]
            let events = ClaudeEngine.parse(["type": "control_request", "request_id": "test", "request": request], folder: project)
            guard case let .approval(a)? = events.first else { return nil }
            return a
        }
        check("Permissions · verified project",
              approval(project.path)?.action?.root == project.resolvingSymlinksInPath().path,
              "An explicit project command can be remembered")
        let unknown: [String?] = [nil, ".", other.path, project.path + "/link/.."]
        check("Permissions · unknown or different working directory",
              unknown.allSatisfy { cwd in approval(cwd).map { $0.action == nil } == true },
              "The provider still asks, with only a one-time decision")
        try "sample".write(to: project.appendingPathComponent("sample.swift"), atomically: true, encoding: .utf8)
        let input = ["file_path": project.path + "/link/../sample.swift"]
        check("Permissions · symlink and parent directory",
              RuleAction.make("Read", input, folder: project) == nil,
              "A path outside the project must not match a project file with the same name")
    } catch { check("Permissions · temporary project", false, "Could not prepare test folders") }

    do {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Preferences.MD")
        let demo = "# Replies\r\nBe brief.\r\n## Dates\r\nISO dates.\r\n\r\nInclude time zone.\r\n# Again\r\nbe brief."
        try demo.write(to: url, atomically: true, encoding: .utf8)
        let entries = try MemoryImport.parse(MemoryImport.read(url), markdown: true, existing: [" Be brief. "])
        check("Memory · import is opt-in",
              entries.map(\.title) == ["Replies", "Dates", "Again"] &&
              entries.map(\.duplicate) == [true, false, true] && entries.allSatisfy { !$0.selected },
              "Sections are selectable, repeat entries flagged, no preselection")
        check("Memory · retains paragraph breaks", entries.dropFirst().first?.text == "ISO dates.\n\nInclude time zone.",
              "Markdown within sections stays together")
        let plain = try MemoryImport.parse("# plain\n\n# plain\n\nTwo", markdown: false, existing: [])
        check("Memory · text paragraphs", plain.map(\.text) == ["# plain", "# plain", "Two"] &&
              plain.map(\.duplicate) == [false,true,false], "Plain text preserves leading hashes")
        let binary = root.appendingPathComponent("Binary.txt")
        try Data([0, 65]).write(to: binary)
        check("Memory · reject unsupported files",
              (try? MemoryImport.read(binary)) == nil && (try? MemoryImport.read(root.appendingPathComponent("PDF.pdf"))) == nil &&
              (try? MemoryImport.parse(String(repeating: "a", count: MemoryImport.maxBytes + 1), markdown: false, existing: [])) == nil,
              "Binary and oversized input cannot be imported")
        check("Memory · reject control tags", !MemoryImport.valid("<memory>text</memory>") &&
              !MemoryImport.valid("<FORGET>remove</FORGET>") && !MemoryImport.valid("   ") &&
              MemoryImport.valid("Prefer small commits."), "Review blocks empty and structural entries")
    } catch { check("Memory · local import", false, "Unexpected file or parser error") }

    var reply = ChatMessage(author: .claude, text: "Visible text")
    reply.thinking = "Hidden analysis"
    reply.files = ["/example"]
    reply.mark = "internal-id"
    let result = SettingsExport.transcript([ChatMessage(author: .notice, text: "internal notice"), reply])
    check("Settings · export content", result == "Assistant\nVisible text",
          "Export only conversation text without tool state, paths, reasoning or marks")
}
