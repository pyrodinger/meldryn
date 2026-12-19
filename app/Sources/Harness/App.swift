import AppKit
import SwiftUI
import UserNotifications

@main
struct HarnessApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let model = AppModel.shared
    private let accounts = Accounts.shared

    init() {
        Sharing.start()
        // macOS thickens light text on dark by default, which makes Geist look heavy and grey. Draw it as designed.
        UserDefaults.standard.set(0, forKey: "AppleFontSmoothing")
    }

    private var commandsBlocked: Bool {
        model.modalPresented || Workspace.shared.sheet != nil
    }

    var body: some Scene {
        Window("Meldryn", id: "main") {
            RootView()
                .environment(model)
                .environment(accounts)
                .frame(minWidth: 960, minHeight: 600)
                .onAppear {
                    delegate.model = model
                    Appearance.apply(UserDefaults.standard.string(forKey: "appearance") ?? "system")
                    accounts.refresh()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(replacing: .appInfo) { Button("About Meldryn") { BuildInfo.about() } }
            CommandGroup(after: .appInfo) { CheckForUpdatesItem().disabled(commandsBlocked) }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { model.openSettings() }.keyboardShortcut(",").disabled(commandsBlocked)
            }
            CommandGroup(replacing: .newItem) {
                Button("New Chat") { model.newSession() }.keyboardShortcut("n").disabled(commandsBlocked)
            }
            CommandGroup(after: .sidebar) {
                Button("Search chats") { Workspace.shared.sheet = .search }.keyboardShortcut("k").disabled(commandsBlocked)
                Button("Recent chats") { Workspace.shared.sheet = .recent }.keyboardShortcut(.tab, modifiers: .control).disabled(commandsBlocked)
                Button("Quick actions") { Workspace.shared.sheet = .actions }.keyboardShortcut("p", modifiers: [.command, .shift]).disabled(commandsBlocked)
                Divider()
                Button(model.sidebarVisible ? "Hide Sidebar" : "Show Sidebar") { model.toggleSidebar() }.keyboardShortcut("s", modifiers: [.command, .control]).disabled(commandsBlocked)
                Button(model.focusMode ? "Exit Focus Mode" : "Focus Mode") { model.focusMode.toggle() }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(commandsBlocked)
                Button("Larger Text") { zoom(0.1) }.keyboardShortcut("+").disabled(commandsBlocked)
                Button("Smaller Text") { zoom(-0.1) }.keyboardShortcut("-").disabled(commandsBlocked)
                Button("Actual Size") { zoom(0) }.keyboardShortcut("0").disabled(commandsBlocked)
                Divider()
                Button(model.detailsVisible ? "Hide Details" : "Show Details") { model.toggleDetails() }.keyboardShortcut("i").disabled(commandsBlocked)
                Button("Terminal") { model.detailsVisible && model.panelTab == .terminal ? (model.panelTab = .overview) : model.openPanel(.terminal) }.keyboardShortcut("`", modifiers: .control).disabled(commandsBlocked)
                Button("Browser") { model.detailsVisible && model.panelTab == .browser ? (model.panelTab = .overview) : model.openPanel(.browser) }.keyboardShortcut("b", modifiers: [.command, .shift]).disabled(commandsBlocked)
            }
        }
    }

    private func zoom(_ by: Double) {
        let scale = UserDefaults.standard.object(forKey: "chatTextScale") as? Double ?? 1
        UserDefaults.standard.set(by == 0 ? 1 : max(0.8, min(1.6, scale + by)), forKey: "chatTextScale")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var model: AppModel?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model?.sessions.contains(where: { $0.isWorking || !$0.sideRuns.isEmpty }) == true ||
            Terminals.sets.values.contains(where: { $0.tabs.contains { !$0.exited && !$0.atPrompt } }) else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit while work is running?"
        alert.informativeText = "Running replies and terminal commands will stop. Queued messages will wait for you."
        alert.addButton(withTitle: "Keep working")
        alert.addButton(withTitle: "Quit")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) {
        model?.shutdownAll()
        Telemetry.flush()
        Store.shared.flush()   // queued saves finish, and anything unsaved gets one more go, before quitting
    }

    /// A plain kill (an update, a restart from Terminal) gets the same care as Quit.
    private var termination: DispatchSourceSignal?
    func applicationDidFinishLaunching(_ notification: Notification) {
        ToolServer.shared.start()
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            self?.model?.shutdownAll()
            Telemetry.flush()
            Store.shared.flush()
            exit(0)
        }
        source.resume()
        termination = source
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        if CommandLine.arguments.contains("--wake") { AppModel.shared.quitAfterWake() } else { Updates.shared.start() }
    }

    /// Clicking a notification opens its chat.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let chat = (info["session"] as? String).flatMap(UUID.init(uuidString:))
        let message = (info["message"] as? String).flatMap(UUID.init(uuidString:))
        DispatchQueue.main.async {
            let model = AppModel.shared
            if let chat, let s = model.sessions.first(where: { $0.id == chat }) {
                s.jumpTarget = message
                model.select(s)
                NSApp.activate(ignoringOtherApps: true)
            }
            done()
        }
    }

    /// Shown even while Harness is in front, since it's about another chat.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    @Environment(Accounts.self) private var accounts
    @AppStorage("sidebarWidth") private var sidebarWidth = 232.0
    @StateObject private var drag = Box<Double?>(nil)

    private func checkSelectedModel() {
        guard let s = model.selected, model.isPlaceholder(s), !model.showSetup,
              !accounts.connected.contains(s.provider), !accounts.connected.isEmpty else { return }
        let (choice, notice) = ModelPreferences.newChat(fixed: s.model, accounts: accounts.byProvider)
        model.setModel(s, model: choice, effort: ModelPreferences.supportedEffort(choice))
        model.banner = notice
    }

    var body: some View {
        @Bindable var app = model
        let workspace = Workspace.shared
        let covered = model.showSettings || model.showSetup || model.chatSharing != nil || workspace.sheet != nil
        GeometryReader { geo in
            let details = model.detailsVisible && !model.showSchedules && workspace.page == nil
            let width = min(sidebarWidth, max(200, geo.size.width - (details || model.selected?.showBookmarks == true ? 850 : 540)))
            let sidebar = model.sidebarVisible
            HStack(spacing: 0) {
                if sidebar {
                    Sidebar().frame(width: width)
                        .overlay(alignment: .trailing) {
                            Color.clear.frame(width: 6).contentShape(Rectangle())
                                .onHover { $0 ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
                                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                    .onChanged { value in
                                        if drag.value == nil { drag.value = width }
                                        sidebarWidth = min(380, max(200, (drag.value ?? width) + value.translation.width))
                                    }.onEnded { _ in drag.value = nil })
                        }
                }
                VStack(spacing: 0) {
                    if !sidebar && (model.showSchedules || workspace.page != nil || model.selected == nil) {
                        HStack {
                            Button { model.toggleSidebar() } label: { Image(systemName: "sidebar.left") }
                                .buttonStyle(.plain).accessibilityLabel("Show sidebar")
                            Spacer()
                            Button { model.newSession() } label: { Image(systemName: "square.and.pencil") }
                                .buttonStyle(.plain).accessibilityLabel("New chat")
                        }.padding(.leading, 80).padding(.trailing, 16).frame(height: 32)
                    }
                    if !model.showSetup && !model.showSettings && !model.focusMode && model.selected?.isWorking != true {
                        SharingInvitation().frame(maxWidth: 560).padding(.horizontal, 12)
                    }
                    if let notice = model.banner {
                        HStack {
                            Text(notice).font(Fonts.small).foregroundStyle(Palette.text2)
                            if model.undoRule != nil { Button("Undo") { model.undoPermission() }.buttonStyle(.link) }
                            Button { model.banner = nil } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain).accessibilityLabel("Dismiss")
                        }.padding(8)
                    }
                    HStack(spacing: 0) {
                        if model.showSchedules { SchedulesView() }
                        else if workspace.page != nil { WorkspacePageView() }
                        else if let s = model.selected {
                            ChatView(session: s).id(s.id)
                            if s.showBookmarks && !model.focusMode {
                                ChatIndex(session: s) { s.jumpTarget = $0 }.id(s.id)
                                    .frame(width: 302)
                                    .overlay(alignment: .leading) { Rectangle().fill(Palette.border).frame(width: 1) }
                            } else if details {
                                DetailsPanel(session: s, maximumWidth: min(760, max(DetailsPanel.minimumWidth, geo.size.width - (sidebar ? width : 0) - 510))).id(s.id)
                            }
                        } else {
                            PrimaryButton(label: "New chat", icon: "plus") { model.newSession() }
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(Palette.bg)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border).allowsHitTesting(false))
                .padding(.vertical, 8).padding(.trailing, 8).padding(.leading, sidebar ? 0 : 8)
            }
        }
        .background(Palette.sidebar)
        .overlay(alignment: .top) { StoreBanner() }
        .overlay { MenuLayer() }
        .overlay { PictureLayer() }
        .disabled(covered)
        .allowsHitTesting(!covered)
        .accessibilityHidden(covered)
        .overlay {
            if let sharing = model.chatSharing {
                ShareSheet(sharing: sharing)
                    .onAppear { NSApp.keyWindow?.makeFirstResponder(nil) }
                    .onDisappear { NotificationCenter.default.post(name: .focusComposer, object: nil) }
            } else if model.showSetup {
                SetupView(close: {
                    model.showSetup = false
                    if model.selected == nil { model.newSession() }
                    checkSelectedModel()
                    NotificationCenter.default.post(name: .focusComposer, object: nil)
                })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.bg)
            } else if model.showSettings {
                ZStack {
                    Color.black.opacity(0.42).onTapGesture { model.showSettings = false }
                    SettingsView(close: { model.showSettings = false }, setup: {
                        model.showSetup = true
                        model.showSettings = false
                    })
                    .contentShape(Rectangle())
                }
                .onAppear { NSApp.keyWindow?.makeFirstResponder(nil) }
                .onDisappear {
                    if !model.showSetup { NotificationCenter.default.post(name: .focusComposer, object: nil) }
                }
            } else if let sheet = workspace.sheet {
                ZStack {
                    Color.black.opacity(0.42).onTapGesture {
                        switch sheet {
                        case .search, .recent, .actions, .move: workspace.sheet = nil
                        default: break
                        }
                    }
                    WorkspaceSheetView(sheet: sheet).id(sheet)
                }
                .onDisappear {
                    if !model.showSettings && !model.showSetup && workspace.sheet == nil {
                        NotificationCenter.default.post(name: .focusComposer, object: nil)
                    }
                }
            }
        }
        .sheet(isPresented: $app.showReport) { ReportPreview() }
        .ignoresSafeArea()
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Telemetry.record(.activeDay)
        }
        .onChange(of: accounts.connected, initial: true) { _, connected in
            for p in connected { Telemetry.record(.providerConnected, providers: [p]) }
        }
        .onAppear {
            guard !CommandLine.arguments.contains("--wake") else { return }
            if NSApp.isActive { Telemetry.record(.activeDay) }
            if !model.sessions.isEmpty {
                UserDefaults.standard.set(true, forKey: "setupComplete")
            }
            model.showSetup = SetupView.shouldPresent(completed: UserDefaults.standard.bool(forKey: "setupComplete"),
                                                       hasChats: !model.sessions.isEmpty, wake: false)
            if model.selected == nil && !model.showSetup { model.newSession() }
        }
        .onChange(of: accounts.byProvider) {
            model.refreshLimits(force: true)
            ModelPreferences.refresh(accounts.byProvider)
            checkSelectedModel()
        }
    }
}
