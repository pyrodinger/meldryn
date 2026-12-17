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
                Text("You can restore it from Recently deleted. Files stay in place.")
                    .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer()
                    SecondaryButton(label: "Cancel") { FloatingMenu.shared.close() }
                    DangerButton(label: "Delete") { FloatingMenu.shared.close(); model.trash(session) }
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
                MenuItem(icon: "folder", title: "Move to project…") { close(); Workspace.shared.sheet = .move(session.id) }
                MenuItem(icon: "bell", title: "Notifications…") { close(); Workspace.shared.sheet = .notifications(session.id) }
                if session.unread {
                    MenuItem(icon: "envelope.open", title: "Mark as read") { close(); session.unread = false; session.chatState.firstUnread = nil; model.save(session) }
                } else if !session.messages.isEmpty {
                    MenuItem(icon: "envelope.badge", title: "Mark as unread") { close(); session.chatState.firstUnread = session.messages.last?.id; model.markUnread(session) }
                }
                MenuDivider()
                if session.folder != model.scratch {
                    MenuItem(icon: "folder", title: "Show folder in Finder") { close(); NSWorkspace.shared.activateFileViewerSelecting([session.folder]) }
                }
                MenuItem(icon: "square.and.arrow.up", title: "Export…") { close(); Workspace.shared.sheet = .export(session.id) }
                MenuItem(icon: "doc.on.doc", title: "Copy as Markdown") { close(); model.copyMarkdown(session) }
                MenuDivider()
                MenuItem(icon: session.archived ? "tray.and.arrow.up" : "archivebox", title: session.archived ? "Unarchive" : "Archive") { close(); model.toggleArchive(session) }
                MenuItem(icon: "trash", title: "Delete…", enabled: !session.isWorking && session.sideRuns.isEmpty && !session.needsYou, red: true) { confirming.value = true }
            }
        }
    }
}

struct AccountMenu: View {
    @Environment(Accounts.self) private var accounts
    @Environment(AppModel.self) private var model
    @AppStorage("profileDisplayName") private var name = UserProfile.displayName

    var body: some View {
        let signedIn = accounts.connected
        let measured = signedIn.filter { UsagePanel.tightest(model.usage(for: $0)) != nil }
        MenuPanel(width: 320) {
            VStack(spacing: 0) {
                Button { close(); model.openSettings("profile") } label: {
                    HStack(spacing: 10) {
                        ProfileAvatar(size: 32)
                        Text(name).font(Fonts.bodyStrong).lineLimit(1)
                        Spacer()
                        Image(systemName: "pencil").font(.system(size: 13)).foregroundStyle(Palette.text2)
                    }
                    .padding(.horizontal, 10).frame(height: 48)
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
                    .padding(.horizontal, 10).frame(height: 30)
                    ForEach(measured, id: \.self) { provider in
                        Button { close(); model.openSettings("accounts") } label: {
                            HStack(spacing: 10) {
                                Avatar(provider: provider, size: 24)
                                Text(provider.name).font(Fonts.panel).foregroundStyle(Palette.text)
                                Spacer(minLength: 4)
                                PlanRemaining(usage: model.usage(for: provider), width: 56)
                            }
                            .padding(.horizontal, 10).frame(height: 42).contentShape(Rectangle())
                        }.buttonStyle(.plain).help("Manage \(provider.name)")
                    }
                    MenuDivider()
                }
                if !signedIn.isEmpty {
                    MenuItem(icon: "person", title: "Manage accounts") { close(); model.openSettings("accounts") }
                        .frame(height: 40)
                } else {
                    MenuItem(icon: "person", title: "Add account…") {
                        close()
                        accounts.addingAccount = true
                        model.showSetup = true
                    }.frame(height: 40)
                }
                MenuItem(icon: "text.alignleft", title: "Settings", key: "⌘,") { close(); model.openSettings() }
                    .frame(height: 40)
                MenuDivider()
                MenuItem(title: "Quit Meldryn", key: "⌘Q") { NSApp.terminate(nil) }.frame(height: 40)
            }.padding(6)
        }
    }
}
