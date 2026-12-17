import AppKit
import SwiftUI

/// Our own menus, drawn in the app's style instead of macOS's. One floats at a time, over everything;
/// a click outside or Escape closes it.
@Observable
final class FloatingMenu {
    static let shared = FloatingMenu()
    private(set) var content: AnyView?
    private(set) var point = CGPoint.zero    // window coordinates, top-left origin
    private(set) var upward = false          // grows up from the point (menus at the bottom of the window)
    private(set) var token = UUID()

    func show<V: View>(at point: CGPoint, upward: Bool = false, @ViewBuilder _ content: () -> V) {
        self.point = point
        self.upward = upward
        self.content = AnyView(content())
        token = UUID()
    }

    func close() { content = nil }

    /// Where the mouse is now, in the same coordinates SwiftUI's global space uses.
    static var mouseInWindow: CGPoint? {
        guard let w = NSApp.keyWindow ?? NSApp.mainWindow, let view = w.contentView else { return nil }
        let p = w.mouseLocationOutsideOfEventStream
        return CGPoint(x: p.x, y: view.bounds.height - p.y)
    }
}

/// Sits over the whole window (RootView) and shows the open menu.
struct MenuLayer: View {
    private let menu = FloatingMenu.shared

    var body: some View {
        if let content = menu.content {
            GeometryReader { g in
                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { menu.close() }
                    content
                        .fixedSize()
                        .alignmentGuide(.leading) { d in -min(max(8, menu.point.x), g.size.width - d.width - 8) }
                        .alignmentGuide(.top) { d in
                            -(menu.upward ? max(8, menu.point.y - d.height) : min(menu.point.y, g.size.height - d.height - 8))
                        }
                        .id(menu.token)
                }
            }
            .background(Button("") { menu.close() }.keyboardShortcut(.escape, modifiers: []).opacity(0))
            .transition(.opacity)
        }
    }
}

/// The menu's surface: our surface colour, a strong border, a soft shadow.
struct MenuPanel<Content: View>: View {
    var width: CGFloat = 240
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(4)
            .frame(width: width, alignment: .leading)
            // The shadow sits on the panel's shape only. On the whole view, SwiftUI shadows every row too.
            .background(RoundedRectangle(cornerRadius: 12).fill(Palette.surface).shadow(color: .black.opacity(0.4), radius: 16, y: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.borderStrong))
    }
}

private func close() { FloatingMenu.shared.close() }

// MARK: The session menu

/// Right-click a chat in the sidebar (or its ⋯): pin, rename, unread, folder, copy, archive, delete.
struct SessionMenu: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let rename: () -> Void
    @StateObject private var confirming = Box(false)

    var body: some View {
        if confirming.value {
            VStack(alignment: .leading, spacing: 12) {
                Text("Delete “\(session.title)”?").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text("The chat is removed from this app. Files in its folder stay as they are.")
                    .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer()
                    SecondaryButton(label: "Cancel") { FloatingMenu.shared.close() }
                    DangerButton(label: "Delete") { FloatingMenu.shared.close(); model.delete(session) }
                        .keyboardShortcut(.return, modifiers: [])
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(width: 280, alignment: .leading)
            // The shadow sits on the panel's shape only. On the whole view, SwiftUI shadows every row too.
            .background(RoundedRectangle(cornerRadius: 12).fill(Palette.surface).shadow(color: .black.opacity(0.4), radius: 16, y: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.borderStrong))
        } else {
            MenuPanel {
                MenuItem(icon: session.pinned ? "pin.slash" : "pin", title: session.pinned ? "Unpin" : "Pin") { close(); model.togglePin(session) }
                MenuItem(icon: "pencil", title: "Rename") { close(); rename() }
                if !session.unread && !session.messages.isEmpty {
                    MenuItem(icon: "envelope.badge", title: "Mark as unread") { close(); model.markUnread(session) }
                }
                MenuDivider()
                if session.folder != model.scratch {
                    MenuItem(icon: "folder", title: "Show folder in Finder") { close(); NSWorkspace.shared.activateFileViewerSelecting([session.folder]) }
                }
                MenuItem(icon: "doc.on.doc", title: "Copy as Markdown") { close(); model.copyMarkdown(session) }
                MenuDivider()
                MenuItem(icon: session.archived ? "tray.and.arrow.up" : "archivebox", title: session.archived ? "Unarchive" : "Archive") { close(); model.toggleArchive(session) }
                MenuItem(icon: "trash", title: "Delete…", red: true) { confirming.value = true }
            }
        }
    }
}

// MARK: The account menu

/// From the account button at the bottom of the sidebar: each account with its plan, then Settings, Accounts, Quit.
struct AccountMenu: View {
    @Environment(Accounts.self) private var accounts
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settingsTab") private var settingsTab = "accounts"

    var body: some View {
        MenuPanel(width: 280) {
            PlanUsage()
            MenuDivider()
            ForEach([Provider.claude, .openai, .grok], id: \.self) { p in
                let a = accounts.byProvider[p]
                AccountRow(provider: p, detail: detail(a), on: a?.signedIn == true) {
                    FloatingMenu.shared.close(); settingsTab = "accounts"; openSettings()
                }
            }
            MenuDivider()
            MenuItem(icon: "gearshape", title: "Settings", key: "⌘,") { close(); openSettings() }
            MenuItem(icon: "person.2", title: "Accounts") { close(); settingsTab = "accounts"; openSettings() }
            MenuDivider()
            MenuItem(icon: "rectangle.portrait.and.arrow.right", title: "Quit Meldryn", key: "⌘Q") { NSApp.terminate(nil) }
        }
    }

    private func detail(_ a: Accounts.Account?) -> String {
        guard let a else { return "Checking…" }
        if !a.installed { return "\(a.tool) not installed" }
        guard a.signedIn else { return "Signed out" }
        return [a.plan, "signed in"].compactMap { $0 }.joined(separator: " · ")
    }
}

/// What's left on each plan, read from each tool: the 5-hour window and the week, with when they reset.
private struct PlanUsage: View {
    @Environment(Accounts.self) private var accounts
    var body: some View {
        let m = AppModel.shared
        VStack(alignment: .leading, spacing: 12) {
            Text("Plan usage").font(Fonts.smallStrong).foregroundStyle(Palette.text2)
            ForEach([Provider.claude, .openai, .grok], id: \.self) { p in
                if let u = m.usage(for: p), u.fiveHour != nil || u.weekly != nil {
                    VStack(alignment: .leading, spacing: 6) {
                        Text([p.agent, accounts.byProvider[p]?.plan].compactMap { $0 }.joined(separator: " · "))
                            .font(Fonts.smallStrong).foregroundStyle(Palette.text)
                        if let f = u.fiveHour { line("5-hour", 1 - f, u.fiveHourResets, p) }
                        if let w = u.weekly { line("Week", 1 - w, u.weeklyResets, p) }
                        // Old numbers say so, and why there are no newer ones.
                        if u.stale() {
                            Text([m.limitReads[p].map(\.words)?.nilIfEmpty, u.at.map { "from " + $0.formatted(date: Calendar.current.isDateInToday($0) ? .omitted : .abbreviated, time: .shortened) }]
                                .compactMap { $0 }.joined(separator: " · ").nilIfEmpty ?? "From an earlier session")
                                .font(Fonts.small).foregroundStyle(Palette.text3)
                        }
                    }
                } else if let r = m.limitReads[p], r != .missing, let why = r.words.nilIfEmpty {
                    HStack {
                        Text(p.agent).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                        Spacer()
                        Text(why).font(Fonts.small).foregroundStyle(Palette.text2)
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
    private func line(_ label: String, _ left: Double, _ resets: Date?, _ p: Provider) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(Fonts.small).foregroundStyle(Palette.text2)
                Spacer()
                Text("\(Int((max(0, left) * 100).rounded()))% left" + (resets.map { " · " + $0.formatted(Calendar.current.isDateInToday($0) ? .dateTime.hour().minute() : .dateTime.weekday(.abbreviated)) } ?? ""))
                    .font(Fonts.small).foregroundStyle(Palette.text2)
            }
            Bar(fraction: left, color: p == .claude ? Palette.claude : p == .grok ? Palette.grok : Palette.text2)
        }
    }
}

private struct AccountRow: View {
    let provider: Provider
    let detail: String
    let on: Bool
    let action: () -> Void
    @StateObject private var hover = Box(false)

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Avatar(provider: provider, size: 24)
                VStack(alignment: .leading, spacing: 0) {
                    Text(provider.name).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                    Text(detail).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
                }
                Spacer(minLength: 8)
                Circle().fill(on ? Palette.green : Palette.text3).frame(width: 8, height: 8)
            }
            .padding(8)
            .background(hover.value ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.value = $0 }
    }
}
