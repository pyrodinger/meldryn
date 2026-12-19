"""Prepare a temporary copy for offscreen tests, failing closed on changed injection points."""
from pathlib import Path
import plistlib
import re


def substitute(file, pattern, replacement):
    path = Path("src", file + ".swift")
    value, count = re.subn(pattern, lambda _: replacement, path.read_text(), flags=re.S)
    if count != 1:
        raise RuntimeError(f"Expected one match for {pattern} in {file}, found {count}")
    path.write_text(value)


def expose_presentation(file, view, content):
    # Install the view's own @State and @Environment without activating a key window.
    path = Path("src", file + ".swift")
    source = path.read_text()
    start = source.index("struct " + view + ": View {")
    body = source.index("    var body: some View {", start)
    path.write_text(source[:body] + """
    var fixturePresentation: Bool = false
    @ViewBuilder var body: some View {
        if fixturePresentation {
            """ + content + """
        } else { standardBody }
    }
    @ViewBuilder private var standardBody: some View {""" + source[body + len("    var body: some View {"):])


version = plistlib.loads(Path("sourceVersion.plist").read_bytes())["CFBundleShortVersionString"]
for provider in ["Codex", "Grok", "Claude"]:
    substitute(provider + "Engine", r"static var executable: URL\? = \{.*?\n    \}\(\)", "static var executable: URL? = nil")
substitute("GrokEngine", r"static let home: String = getpwuid[^\n]+", "static let home: String = NSHomeDirectory()")
substitute("Accounts", "private\\(set\\) var byProvider", "var byProvider")
substitute("Accounts", r"func refresh\(\) \{\n.*?\n    \}", "func refresh() {}")
substitute("Accounts", r"func signOut\(_ p: Provider\) \{.*?\n    \}",
           "func signOut(_ p: Provider) { byProvider[p]?.signedIn = false }")
if "func presentMenu(above" in Path("src/Sidebar.swift").read_text():
    substitute("Sidebar", r"\.onDisappear \{ dismissMenu\(\) \}", """.onDisappear { dismissMenu() }
                .onAppear {
                    guard accountMenus.contains(fixture) else { return }
                    DispatchQueue.main.async { presentMenu(above: g.frame(in: .global)) }
                }""")
    substitute("Menus", r"private var confirmingLogout = Box\(false\)",
               'private var confirmingLogout = Box(fixture == "menu-logout")')
substitute("AppModel", r"\n        load\(\).*?\n    \}", "\n    }")
substitute("ModelPreferences", r"static func refresh\(_ current: .*?\n    \}", "static func refresh(_ current: [Provider: Accounts.Account]) {}")
substitute("Updates", r"static var current: String \{[^\n]+", 'static var current: String { "' + version + '" }')
substitute("GrokBots", r"struct BotKeychain: BotKeys \{.*?\n\}", """struct BotKeychain: BotKeys {
    func remove(_ id: UUID) { fatalError("Unexpected key removal") }
    func saveKey(_ key: String, for id: UUID) -> Bool { fatalError("Unexpected key save") }
    func readKey(_ id: UUID) -> String? { fatalError("Unexpected key lookup") }
}""")
substitute("Collaboration", r'row\(key: "all", icon: nil, title: "Everyone", current: Self.summary\(members\)\)', '''
            Color.clear.frame(height: 0).onAppear {
                if fixture == "access" { openRow.value = members.first?.id.uuidString }
            }
            row(key: "all", icon: nil, title: "Everyone", current: Self.summary(members))''')
substitute("ChangesPanel", r"private func loadGit\(\) \{.*?\n    \}", """private func loadGit() {
        git.value = GitState(loaded: true, branch: "main")
    }""")
substitute("ChangesPanel", r"private func loadDiff\(_ path: String\) \{.*?\n    \}", "private func loadDiff(_ path: String) {}")
substitute("ChatFiles", r"private var expanded = Box\(false\)", 'private var expanded = Box(fixture == "files")')
for view in ["ModelPicker", "Composer", "QueueEditor", "QueueEntry"]:
    substitute("Chat", "private struct " + view + ":", "struct " + view + ":")
expose_presentation("Chat", "Composer", "editor.onAppear { text.value = session.draftText }")
if "struct TeamRoster:" not in Path("src/Collaboration.swift").read_text():
    collaboration = Path("src/Collaboration.swift").read_text()
    roster = collaboration.split(".popover(isPresented: $members.value) {", 1)[1].split("\n                    }\n", 1)[0]
    expose_presentation("Collaboration", "MemberChips", "let team = session.synced.filter { !$0.once }\n" + roster)
    Path("main.swift").write_text(Path("main.swift").read_text().replace(
        "TeamRoster(session: session, invite: {})", "MemberChips(session: session, fixturePresentation: true)"))
substitute("MemoryImport", r"switch stage\.value \{\n            case \.idle: dropArea", r'''switch stage.value {
            case .idle: dropArea.onAppear {
                if fixture == "memory-import" || fixture == "memory-edit" {
                    preview("# Titles\nUse short headings.\n# Checkout\nKeep labels in sentence case.\n# Emails\nUse British spelling in customer emails.",
                            name: "project-guidelines.md", markdown: true)
                    rows.value[0].selected = true
                    if fixture == "memory-edit" { stage.value = .edit }
                } else if fixture == "memory-paste" {
                    pasted.value = "Use short headings."
                    stage.value = .paste
                }
            }''')
if Path("src/DesignControls.swift").is_file():
    substitute("DesignControls", r"struct ActionPopover<Label: View, Content: View>: View \{", """
struct ActionPopover<Label: View, Content: View>: View {
    var fixtureApproval = false""")
    substitute("PermissionRules", r"ActionPopover\(width:", "ActionPopover(fixtureApproval: true, width:")
    substitute("DesignControls", r"Button \{ open\.value\.toggle\(\) \} label: \{ label\(\)\.contentShape\(Rectangle\(\)\) \}", """
        Button { open.value.toggle() } label: { label().contentShape(Rectangle()) }
            .anchorPreference(key: VisualChoiceAnchor.self, value: .bounds) { anchor in
                guard fixtureApproval && fixture == "approval-options" else { return nil }
                let list = MenuList(width: width) { content {} }
                return (anchor, width, AnyView(list))
            }""")
    substitute("Chat", r"\.overlay\(alignment: \.bottomTrailing\) \{ mine \}", """
            .overlay(alignment: .bottomTrailing) { mine }
            .onAppear { if fixture == "message-actions" && !bookmarked { hover.value = true } }""")
    substitute("DesignControls", r"\.accessibilityLabel\(label\)\.accessibilityValue\(title\)", """
        .anchorPreference(key: VisualChoiceAnchor.self, value: .bounds) { anchor in
            guard fixture == "model-options", label == Provider.openai.agent + " model" else { return nil }
            let list = ChoiceList(label: label, options: options, selected: selected, width: menuWidth, pick: pick)
            return (anchor, menuWidth, AnyView(list))
        }
        .accessibilityLabel(label).accessibilityValue(title)""")
substitute("Chat", "private struct Conversation: View {", """private struct Conversation: View {
    @FocusState private var fixtureFocus: Bool""")
substitute("Chat", r"\.onKeyPress\(keys: \[\.upArrow, \.downArrow\]\)", """
            .focused($fixtureFocus)
            .onAppear {
                if fixture == "restored" { DispatchQueue.main.async { fixtureFocus = true } }
            }
            .onKeyPress(keys: [.upArrow, .downArrow])""")
substitute("SetupView", r"Box\(Phase.connect\)", 'Box(Self.visualPhase)')
substitute("SetupView", "private enum Phase: Equatable", '''
    private static var visualPhase: Phase {
        switch fixture {
        case "setup-signin": return .signingIn(.openai)
        case "setup-choose": return .pick
        case "setup-profile": return .personalize
        default: return .connect
        }
    }

    private enum Phase: Equatable''')
substitute("SetupView", r"private var chosen = Box<Provider\?>\(nil\)", 'private var chosen = Box<Provider?>(.openai)')
app = Path("excluded").read_text()
start = app.index("struct RootView: View")
end = app.index(".ignoresSafeArea()", start)
Path("Shell.swift").write_text("import SwiftUI\n" + app[start:end] + ".ignoresSafeArea()\n    }\n}\n")

if Path("src/ContinuationBrief.swift").exists():
    substitute("AppModel", r"func engine\(for s: Session\) -> any ModelEngine \{", """func engine(for s: Session) -> any ModelEngine {
        if s.chatState.handoff != nil, s.engine == nil { s.engine = ContinuationEngine(s) }""")
