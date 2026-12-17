import SwiftUI

enum ApprovalScope: String, CaseIterable, Identifiable {
    case always = "Always allow", chat = "Allow for this chat", once = "Allow once"
    var id: String { rawValue }
}

struct RuleAction: Equatable {
    let operation: String
    let object: String
    let root: String

    static func make(_ tool: String, _ input: [String: Any], folder: URL) -> Self? {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath().path
        guard root != "/", !root.isEmpty, !folder.pathComponents.contains("..") else { return nil }
        if tool == "Bash" {
            guard let raw = input["command"] as? String, raw.count < 130,
                  let cwd = input["cwd"] as? String, cwd.hasPrefix("/"), !cwd.split(separator: "/").contains(".."),
                  URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path == root else { return nil }
            var command = raw
            for prefix in ["/bin/zsh -lc ", "/bin/bash -lc ", "/bin/sh -c "] where raw.hasPrefix(prefix) {
                let rest = raw.dropFirst(prefix.count)
                guard rest.count > 2, rest.first == rest.last, rest.first == "'" || rest.first == "\"" else { return nil }
                command = String(rest.dropFirst().dropLast())
            }
            guard command.count < 100,
                  Set(input.keys).isSubset(of: ["command", "description", "timeout", "cwd"]),
                  ["pwd", "ls", "ls -la", "git status", "git diff --stat", "swift test", "npm test", "npm run lint", "npm run test"].contains(command)
                    || command.range(of: #"^npm run test:[A-Za-z0-9_-]+\z"#, options: .regularExpression) != nil else { return nil }
            return Self(operation: tool, object: raw, root: root)
        }
        guard ["Read", "Edit"].contains(tool), let path = input["file_path"] as? String, path.hasPrefix("/"),
              !path.split(separator: "/").contains("..") else { return nil }
        let file = URL(fileURLWithPath: path).standardizedFileURL
        guard file.path == file.resolvingSymlinksInPath().path, file.path.hasPrefix(root + "/"),
              ["swift", "css", "ts", "tsx", "js", "jsx", "md", "html", "py", "rs"].contains(file.pathExtension.lowercased()),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        let relative = String(file.path.dropFirst(root.count + 1))
        guard !relative.split(separator: "/").contains(where: { $0.hasPrefix(".") }),
              relative.range(of: "(secret|credential|token|password|keychain)", options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        if tool == "Edit" {
            guard let old = input["old_string"] as? String, !old.isEmpty,
                  let new = input["new_string"] as? String, !new.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  input["replace_all"] as? Bool != true else { return nil }
        }
        return Self(operation: tool, object: relative, root: root)
    }
}

struct PermissionRule: Codable, Hashable, Identifiable {
    let model: String
    let project: String
    let operation: String
    let object: String
    var label: String { operation == "Bash" ? object : operation + " " + object }
    var id: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return "rule:" + ((try? encoder.encode(self))?.base64EncodedString() ?? "")
    }
    static func decode(_ id: String) -> Self? {
        guard id.hasPrefix("rule:"), let data = Data(base64Encoded: String(id.dropFirst(5))) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    static func matching(_ a: Approval, in s: Session) -> Self? {
        guard !s.deleted, s.turnAccess != .plan, s.linkedAsk == nil, s.takeoverAccess == nil,
              s.current?.role != .reviewer, let action = a.action, action.operation == a.tool,
              action.root == s.folder.standardizedFileURL.resolvingSymlinksInPath().path else { return nil }
        return Self(model: s.asker, project: action.root, operation: action.operation, object: action.object)
    }
    static var saved: [Self] {
        get { (UserDefaults.standard.stringArray(forKey: "savedPermissions") ?? []).compactMap(decode) }
        set { UserDefaults.standard.set(newValue.map(\.id), forKey: "savedPermissions") }
    }
    static func permits(_ a: Approval, in s: Session) -> Bool {
        guard let rule = matching(a, in: s) else { return false }
        return s.allowedThisSession.contains(rule.id) || saved.contains(rule)
    }
}

struct ApprovalControls: View {
    @Environment(AppModel.self) private var model
    @AppStorage("approvalScope") private var preference = ApprovalScope.always.rawValue
    let session: Session
    let approval: Approval
    var body: some View {
        let rule = PermissionRule.matching(approval, in: session)
        let choices = ApprovalScope.allCases.filter { $0 != .always || rule?.project != model.scratch.resolvingSymlinksInPath().path }
        let primary = rule == nil ? ApprovalScope.once : (choices.first { $0.rawValue == preference } ?? .chat)
        VStack(alignment: .leading, spacing: 6) {
            if let rule {
                Text([ModelChoice.short(rule.model), URL(fileURLWithPath: rule.project).lastPathComponent, rule.label].joined(separator: " · "))
                    .font(Fonts.small).foregroundStyle(Palette.text2).help(rule.project)
            }
            if approval.tool == "grokbot_send" {
                Text("Always asks").font(Fonts.small).foregroundStyle(Palette.text2)
            }
            HStack(spacing: 6) {
                PrimaryButton(label: approval.tool == "grokbot_send" ? "Send" : primary.rawValue) { approve(primary) }
                if rule != nil {
                    Menu {
                        ForEach(choices.filter { $0 != primary }) { scope in
                            Button(scope.rawValue) { approve(scope) }
                        }
                    } label: { Image(systemName: "chevron.down") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Other approval choices")
                }
                Spacer()
                GhostButton(label: "No") { model.answer(approval, in: session, allow: false) }
            }
        }
    }
    private func approve(_ scope: ApprovalScope) {
        model.answer(approval, in: session, allow: true, forSession: scope == .chat, always: scope == .always)
    }
}

struct SavedRulesView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("approvalScope") private var preference = ApprovalScope.always.rawValue
    @StateObject private var rules = Box(PermissionRule.saved)
    @StateObject private var confirm = Box(false)
    var body: some View {
        SectionLabel(text: "When a model asks")
        SettingsCard {
            VStack(alignment: .leading, spacing: 10) {
                Picker("First choice", selection: $preference) {
                    ForEach(ApprovalScope.allCases) { scope in Text(scope.rawValue).tag(scope.rawValue) }
                }
                Text("Always allow saves your first approval for the same model, action and project. Sends and sensitive actions can’t be saved.")
                    .font(Fonts.small).foregroundStyle(Palette.text2)
                ForEach(rules.value) { rule in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(rule.label).font(Fonts.smallStrong)
                            Text(ModelChoice.short(rule.model) + " · " + rule.project).lineLimit(1).truncationMode(.middle).font(Fonts.small)
                        }
                        Spacer()
                        Button("Revoke") {
                            rules.value.removeAll { $0 == rule }
                            PermissionRule.saved = rules.value
                        }
                    }
                }
                ForEach((model.sessions + model.trashed).filter { !$0.allowedThisSession.isEmpty }) { s in
                    HStack {
                        Text(s.title).lineLimit(1)
                        Spacer()
                        Button("Reset chat permissions") { model.clearGrants(s) }
                    }
                }
                Button("Reset all saved permissions…") { confirm.value = true }
            }.padding(16)
        }
        .alert("Reset all saved permissions?", isPresented: $confirm.value) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                rules.value = []
                PermissionRule.saved = []
                for s in model.sessions + model.trashed { model.clearGrants(s) }
            }
        }
    }
}

extension AppModel {
    func clearGrants(_ s: Session) {
        s.allowedThisSession = []
        if s.inTrash { Store.shared.save(s.record, to: dir.appendingPathComponent(s.id.uuidString + ".json")) }
        else { save(s) }
    }
}
