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
        VStack(alignment: .leading, spacing: 8) {
            if let rule {
                Text([ModelChoice.short(rule.model), URL(fileURLWithPath: rule.project).lastPathComponent, rule.label].joined(separator: " · "))
                    .font(Fonts.small).foregroundStyle(Palette.text2).help(rule.project)
            }
            actions(rule)
        }
    }

    private func actions(_ rule: PermissionRule?) -> some View {
        let choices = ApprovalScope.allCases.filter { $0 != .always || rule?.project != model.scratch.resolvingSymlinksInPath().path }
        let primary = rule == nil ? ApprovalScope.once : (choices.first { $0.rawValue == preference } ?? .chat)
        return HStack(spacing: 10) {
            if rule != nil {
                HStack(spacing: 0) {
                    Button { approve(primary) } label: {
                        Text(primary.rawValue).font(Fonts.smallStrong).lineLimit(1)
                            .padding(.horizontal, 12).frame(height: 30).contentShape(Rectangle())
                    }
                    Rectangle().fill(Palette.onColor.opacity(0.35)).frame(width: 1, height: 16)
                    ActionPopover(width: 264) {
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium))
                            .frame(width: 30, height: 30)
                    } content: { close in
                        ForEach(choices) { scope in
                            MenuItem(title: scope.rawValue, key: scope == .always ? "This project" : nil,
                                     checked: primary == scope) {
                                close()
                                approve(scope)
                            }
                        }.lineLimit(1)
                        MenuDivider()
                        MenuItem(icon: "shield", title: "Permission settings…") {
                            close()
                            UserDefaults.standard.set("defaults", forKey: "permissionsTab")
                            model.openSettings("permissions")
                        }
                    }.accessibilityLabel("Other approval choices")
                }
                .buttonStyle(.plain).foregroundStyle(Palette.onColor)
                .background(Palette.accentFill, in: RoundedRectangle(cornerRadius: 7))
                if primary != .once {
                    GhostButton(label: "Allow once") { approve(.once) }
                }
            } else {
                PrimaryButton(label: approval.tool == "grokbot_send" ? "Send" : "Allow once") { approve(.once) }
            }
            Spacer(minLength: 0)
            if let rule {
                let text = primary == .always ? "This project" : primary == .chat ? "This chat" : "Once"
                Text(text).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
                    .help([ModelChoice.short(rule.model), rule.project, rule.label].joined(separator: " · "))
            } else if approval.tool == "grokbot_send" {
                Text("Always asks").font(Fonts.small).foregroundStyle(Palette.text2)
            }
            GhostButton(label: "Deny") { model.answer(approval, in: session, allow: false) }
        }
    }

    private func approve(_ scope: ApprovalScope) {
        model.answer(approval, in: session, allow: true, forSession: scope == .chat, always: scope == .always)
    }
}

struct PermissionDefaults: View {
    @AppStorage("approvalScope") private var preference = ApprovalScope.always.rawValue

    private var explanation: String {
        switch ApprovalScope(rawValue: preference) ?? .always {
        case .always: "Your first approval saves the rule."
        case .chat: "Your approval applies only to this chat."
        case .once: "The model asks each time."
        }
    }

    var body: some View {
        SectionLabel(text: "When a model asks")
        SettingsCard {
            VStack(spacing: 0) {
                ForEach(ApprovalScope.allCases) { scope in
                    let selected = (ApprovalScope(rawValue: preference) ?? .always) == scope
                    Button { preference = scope.rawValue } label: {
                        HStack(spacing: 12) {
                            Text(scope.rawValue).font(Fonts.panel).foregroundStyle(selected ? Palette.text : Palette.reading)
                            Spacer()
                            if scope == .always {
                                Text("Same model, action and project").font(Fonts.small).foregroundStyle(Palette.text2)
                            }
                            if selected {
                                Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Palette.accent)
                            }
                        }
                        .padding(.horizontal, 10).frame(height: 36)
                        .background(selected ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(5)
        }
        Text(explanation).font(Fonts.small).foregroundStyle(Palette.text2)
        SectionLabel(text: "Actions you can’t save as rules")
        SettingsCard {
            VStack(spacing: 0) {
                exception("arrow.right", "Sending to Grok Bot", "Always asks")
                exception("trash", "Deleting files", "No saved approval")
                exception("shield", "Changing access", "No saved approval")
            }.padding(5)
        }
        Rectangle().fill(Palette.border).frame(height: 1)
        Text("Read-only teammates stay read-only.").font(Fonts.small).foregroundStyle(Palette.text2)
    }

    private func exception(_ icon: String, _ label: String, _ status: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 12)).frame(width: 14).foregroundStyle(Palette.text2)
            Text(label).font(Fonts.panel)
            Spacer()
            Text(status).font(Fonts.small).foregroundStyle(Palette.text2)
        }.padding(.horizontal, 6).frame(height: 30)
    }
}

struct SavedRulesView: View {
    @Environment(AppModel.self) private var model
    @StateObject private var rules = Box(PermissionRule.saved)
    @StateObject private var project = Box<String?>(nil)
    @StateObject private var confirm = Box(false)

    private var chats: [Session] {
        model.sessions.filter { !$0.allowedThisSession.isEmpty }
    }

    var body: some View {
        let grouped = Dictionary(grouping: rules.value, by: \.project)
        VStack(alignment: .leading, spacing: 16) {
            if grouped.isEmpty && chats.isEmpty {
                Text("No saved permissions.").font(Fonts.panel).foregroundStyle(Palette.text2)
            }
            ForEach(grouped.keys.sorted(), id: \.self) { folder in
                let name = URL(fileURLWithPath: folder).lastPathComponent
                let duplicate = grouped.keys.contains { $0 != folder && URL(fileURLWithPath: $0).lastPathComponent == name }
                HStack {
                    Text(duplicate ? folder : name).font(Fonts.bodyStrong).lineLimit(1).truncationMode(.middle).help(folder)
                    Spacer()
                    Button("Reset project…") {
                        project.value = folder
                        confirm.value = true
                    }.buttonStyle(QuietActionStyle())
                }
                SettingsCard {
                    VStack(spacing: 0) {
                        let items = grouped[folder] ?? []
                        ForEach(items) { rule in
                            HStack(spacing: 12) {
                                Avatar(provider: .of(rule.model), size: 24)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(rule.label).font(Fonts.panel).lineLimit(1).truncationMode(.middle).help(rule.label)
                                    Text(ModelChoice.short(rule.model) + "  ·  Always allowed")
                                        .font(Fonts.small).foregroundStyle(Palette.text2)
                                }
                                Spacer()
                                Button("Revoke") {
                                    PermissionRule.saved.removeAll { $0 == rule }
                                    rules.value = PermissionRule.saved
                                }.buttonStyle(QuietActionStyle()).accessibilityLabel("Revoke \(rule.label)")
                            }.padding(.horizontal, 12).frame(height: 60)
                            if rule.id != items.last?.id { Rectangle().fill(Palette.border).frame(height: 1) }
                        }
                    }.padding(5)
                }
            }
            if !grouped.isEmpty {
                Text("Revoking a project rule leaves chat permissions in place.").font(Fonts.small).foregroundStyle(Palette.text2)
            }
            if !chats.isEmpty {
                SectionLabel(text: "Chat permissions")
                SettingsCard {
                    ForEach(chats) { s in
                        HStack {
                            Text(s.title).font(Fonts.panel).lineLimit(1)
                            Spacer()
                            Button("Reset") { model.clearGrants(s) }
                                .buttonStyle(QuietActionStyle()).accessibilityLabel("Reset permissions for \(s.title)")
                        }.padding(.horizontal, 16).frame(height: 44)
                        if s.id != chats.last?.id { Rectangle().fill(Palette.border).frame(height: 1) }
                    }
                }
            }
            if !grouped.isEmpty || !chats.isEmpty {
                Button("Reset all saved permissions…") {
                    project.value = nil
                    confirm.value = true
                }.buttonStyle(QuietActionStyle())
            }
        }
        .alert(project.value == nil ? "Reset all saved permissions?" : "Reset project rules?", isPresented: $confirm.value) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                if let folder = project.value {
                    PermissionRule.saved.removeAll { $0.project == folder }
                } else {
                    PermissionRule.saved = []
                    for s in chats { model.clearGrants(s) }
                }
                rules.value = PermissionRule.saved
            }
        } message: {
            if let folder = project.value { Text("Remove saved rules for \(folder). Individual chat permissions stay in place.") }
            else { Text("Remove saved rules for every project and chat.") }
        }
    }
}

extension AppModel {
    func clearGrants(_ s: Session) {
        s.allowedThisSession = []
        save(s)
    }
}
