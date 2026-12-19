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

struct ShareMenuItem: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let close: () -> Void

    var body: some View {
        let shared = model.sharedChatIDs.contains(session.id)
        if shared || !session.messages.isEmpty {
            MenuItem(icon: shared ? "link" : "square.and.arrow.up", title: shared ? "Manage shared link…" : "Share chat…") {
                close()
                model.shareChat(session)
            }
        }
    }
}

/// Right-click a chat in the sidebar (or its ⋯): pin, rename, unread, folder, copy, archive, delete.
struct SessionMenu: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let rename: () -> Void
    @StateObject private var confirming = Box(false)

    @MainActor private var warning: String {
        var text = "This chat will be deleted forever."
        if model.schedules.contains(where: { $0.chat == session.id || $0.reminderChat == session.id }) {
            text += " Its reminders and check-ins will be removed."
        }
        if Terminals.sets[session.id]?.tabs.contains(where: { !$0.exited }) == true {
            text += " Its terminals will close."
        }
        return text + " Project files stay in place."
    }

    var body: some View {
        if confirming.value {
            VStack(alignment: .leading, spacing: 12) {
                Text("Delete “\(session.title)”?").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text(warning)
                    .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer()
                    SecondaryButton(label: "Cancel") { FloatingMenu.shared.close() }
                    DangerButton(label: "Delete forever") {
                        FloatingMenu.shared.close()
                        guard model.canDelete(session) else {
                            model.banner = "Stop the running work before deleting this chat."
                            return
                        }
                        model.delete(session)
                    }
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
                MenuItem(icon: "folder", title: "Move to project…") { close(); Workspace.shared.sheet = .move(session.id) }
                MenuItem(icon: "bell", title: "Notifications…") { close(); Workspace.shared.sheet = .notifications(session.id) }
                if session.unread {
                    MenuItem(icon: "envelope.open", title: "Mark as read") { close(); session.unread = false; session.chatState.firstUnread = nil; model.save(session) }
                } else if !session.messages.isEmpty {
                    MenuItem(icon: "envelope.badge", title: "Mark as unread") { close(); session.chatState.firstUnread = session.lastNonAdvisory?.id; model.markUnread(session) }
                }
                MenuDivider()
                if session.folder != model.scratch {
                    MenuItem(icon: "folder", title: "Show folder in Finder") { close(); NSWorkspace.shared.activateFileViewerSelecting([session.folder]) }
                }
                ShareMenuItem(session: session, close: close)
                MenuItem(icon: "square.and.arrow.down", title: "Export…") { close(); Workspace.shared.sheet = .export(session.id) }
                MenuItem(icon: "doc.on.doc", title: "Copy as Markdown") { close(); model.copyMarkdown(session) }
                MenuDivider()
                MenuItem(icon: session.archived ? "tray.and.arrow.up" : "archivebox", title: session.archived ? "Unarchive" : "Archive") { close(); model.toggleArchive(session) }
                MenuItem(icon: "trash", title: "Delete…", enabled: model.canDelete(session), red: true) {
                    if model.sharedChatIDs.contains(session.id) {
                        close()
                        model.banner = "Stop sharing this chat before deleting it."
                        model.shareChat(session)
                    } else { confirming.value = true }
                }
            }
        }
    }
}

struct AccountMenu: View {
    @Environment(Accounts.self) private var accounts
    @Environment(AppModel.self) private var model
    @AppStorage("profileDisplayName") private var name = UserProfile.displayName
    @StateObject private var confirmingLogout = Box(false)
    let width: CGFloat

    var body: some View {
        let signedIn = accounts.connected
        let measured = signedIn.filter { UsagePanel.tightest(model.usage(for: $0)) != nil }
        MenuPanel(width: width) {
            if confirmingLogout.value, !signedIn.isEmpty {
                logoutConfirmation(signedIn)
            } else {
                Button { model.openSettings("profile") } label: {
                    HStack(spacing: 8) {
                        ProfileAvatar(size: 28)
                        Text(name).font(Fonts.bodyStrong).lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "pencil").font(.system(size: 12)).foregroundStyle(Palette.text2)
                    }
                    .padding(.horizontal, 8).frame(height: 42)
                    .foregroundStyle(Palette.text).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Edit profile")
                MenuDivider()
                if !measured.isEmpty {
                    HStack {
                        Text("Signed in")
                        Spacer()
                        Text("Plan left")
                    }
                    .font(Fonts.small).foregroundStyle(Palette.text2)
                    .padding(.horizontal, 8).frame(height: 24)
                    ViewThatFits(in: .horizontal) {
                        usageRows(measured, bar: 56)
                        usageRows(measured, bar: 28)
                        usageRows(measured, bar: 0)
                        usageRows(measured, bar: 0, icons: false)
                    }
                    MenuDivider()
                }
                if signedIn.isEmpty {
                    MenuItem(icon: "person.badge.plus", title: "Add account…") {
                        close()
                        accounts.addingAccount = true
                        model.showSetup = true
                    }
                }
                MenuItem(icon: "gearshape", title: "Settings", key: "⌘,") { model.openSettings() }
                MenuItem(icon: "bubble.left", title: "Send feedback") { close(); model.reportProblem() }
                if !signedIn.isEmpty {
                    MenuItem(icon: "rectangle.portrait.and.arrow.right", title: "Log out") {
                        confirmingLogout.value = true
                    }
                }
            }
        }
        .onChange(of: accounts.byProvider) { confirmingLogout.value = false }
    }

    private func usageRows(_ providers: [Provider], bar: CGFloat, icons: Bool = true) -> some View {
        VStack(spacing: 0) {
            ForEach(providers, id: \.self) { provider in
                Button { model.openSettings("accounts") } label: {
                    HStack(spacing: 6) {
                        if icons { Avatar(provider: provider, size: 20) }
                        Text(provider.name).font(Fonts.panel).foregroundStyle(Palette.text).fixedSize()
                        Spacer(minLength: 0)
                        PlanRemaining(usage: model.usage(for: provider), width: bar)
                    }
                    .padding(.horizontal, 8).frame(height: 36).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Manage \(provider.name)")
            }
        }
    }

    private func logoutConfirmation(_ providers: [Provider]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(providers.count == 1 ? "Log out?" : "Log out of all accounts?")
                .font(Fonts.smallStrong).foregroundStyle(Palette.text)
            Text("This also signs you out of \(providers.map(\.tool).formatted()) in Terminal. Your chats stay on this Mac.")
                .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                SecondaryButton(label: "Cancel") { confirmingLogout.value = false }
                DangerButton(label: "Log out") {
                    close()
                    for provider in providers { accounts.signOut(provider) }
                }
            }
        }.padding(8)
    }
}
