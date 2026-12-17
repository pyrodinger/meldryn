import AppKit
import SwiftUI
import UserNotifications

@main
struct HarnessApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let model = AppModel.shared
    private let accounts = Accounts.shared

    init() {
        // macOS thickens light text on dark by default, which makes Geist look heavy and grey. Draw it as designed.
        UserDefaults.standard.set(0, forKey: "AppleFontSmoothing")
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
            CommandGroup(after: .appInfo) { CheckForUpdatesItem() }
            CommandGroup(replacing: .newItem) {
                Button("New Session") { model.newSession() }.keyboardShortcut("n")
            }
            CommandGroup(after: .sidebar) {
                Button(model.showDetails ? "Hide Details" : "Show Details") { model.showDetails.toggle() }.keyboardShortcut("i")
                Button("Terminal") { model.showDetails && model.panelTab == .terminal ? (model.panelTab = .overview) : model.openPanel(.terminal) }.keyboardShortcut("`", modifiers: .control)
                Button("Browser") { model.showDetails && model.panelTab == .browser ? (model.panelTab = .overview) : model.openPanel(.browser) }.keyboardShortcut("b", modifiers: [.command, .shift])
            }
        }
        Settings {
            SettingsView().environment(accounts)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var model: AppModel?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        model?.shutdownAll()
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
        let model = AppModel.shared
        if let id = (response.notification.request.content.userInfo["session"] as? String).flatMap(UUID.init(uuidString:)),
           let s = model.sessions.first(where: { $0.id == id }) {
            model.showSchedules = false
            model.select(s)
            NSApp.activate(ignoringOtherApps: true)
        }
        done()
    }

    /// Shown even while Harness is in front, since it's about another chat.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            Sidebar().frame(width: 232)
            HStack(spacing: 0) {
            if model.showSchedules {
                SchedulesView()
            } else if let s = model.selected {
                ChatView(session: s).id(s.id)
                if model.showDetails { DetailsPanel(session: s) }
            } else {
                VStack(spacing: 12) {
                    Text("No session open").font(Fonts.bodyStrong).foregroundStyle(Palette.text)
                    PrimaryButton(label: "New session", icon: "plus") { model.newSession() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            }
            // The open chat sits in its own panel, a step above the sidebar.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.bg)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border).allowsHitTesting(false))
            .padding(.vertical, 8).padding(.trailing, 8)
        }
        .background(Palette.sidebar)
        .overlay(alignment: .top) { StoreBanner() }
        .overlay { MenuLayer() }
        .overlay { PictureLayer() }
        .ignoresSafeArea()
        .onAppear { if model.sessions.isEmpty { model.newSession() } }
    }
}
