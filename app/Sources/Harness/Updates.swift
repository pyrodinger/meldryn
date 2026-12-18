import AppKit
import CryptoKit
import SwiftUI

/// Looks at the latest release on GitHub about once an hour, and when you come back to the app. When it's newer, the sidebar says so; Update downloads
/// it, checks it was signed by Meldryn's key, and Restart swaps it in. The request says nothing about you.
@Observable
final class Updates {
    static let shared = Updates()

    struct Release: Equatable { var version: String; var page: URL; var zip: URL?; var signature: URL? }
    enum Phase: Equatable { case none, available, downloading(Double), ready(URL), failed(String) }

    private(set) var release: Release?
    private(set) var phase = Phase.none
    private(set) var hidden = false        // Later: out of the way until the app is opened again
    private(set) var checking = false
    private(set) var note: String?         // what the last check you asked for found

    static let publicKey = "Cw3odIF9G64nZhoipzYXL+F/UWQbghzmxvZQl4kbjNs="
    private static let feed = URL(string: ProcessInfo.processInfo.environment["HARNESS_UPDATE_FEED"]
        ?? "https://api.github.com/repos/pyrodinger/meldryn/releases/latest")!
    private let defaults = UserDefaults.standard
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var watch: NSKeyValueObservation?

    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    var automatic: Bool { defaults.object(forKey: "checkForUpdates") as? Bool ?? true }
    var lastCheck: Date? { defaults.object(forKey: "lastUpdateCheck") as? Date }

    func start() {
        checkIfDue()
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in self?.checkIfDue() }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.checkIfDue() }
    }

    private func checkIfDue() {
        // Counted from the last try, not the last answer, or being offline would ask again every time you come back.
        let tried = defaults.object(forKey: "lastUpdateTry") as? Date ?? lastCheck ?? .distantPast
        guard automatic, abs(Date().timeIntervalSince(tried)) >= 3600 else { return }
        check()
    }

    /// `asked`: you pressed Check now, so it answers either way and shows a version you'd hidden.
    func check(asked: Bool = false) {
        guard !checking else { return }
        if case .downloading = phase { return }
        if case .ready = phase { if asked { hidden = false }; return }
        checking = true; note = nil
        defaults.set(Date(), forKey: "lastUpdateTry")
        var request = URLRequest(url: Self.feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: request) { [weak self] data, response, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.checking = false
                switch self.phase { case .downloading, .ready: return; default: break }   // you pressed Update meanwhile
                guard let found = data.flatMap(Self.read) else {
                    if asked { self.note = response == nil ? "Couldn’t check. Are you online?" : "GitHub couldn’t answer just now. Try again later." }
                    return
                }
                self.defaults.set(Date(), forKey: "lastUpdateCheck")
                guard Self.isNewer(found.version, than: Self.current) else {
                    self.release = nil; self.phase = .none; self.note = "Up to date."
                    return
                }
                guard asked || self.defaults.string(forKey: "dismissedUpdate") != found.version else { return }
                if asked || self.release != found { self.hidden = false }   // Later lasts until you open the app again
                self.release = found; self.phase = .available
            }
        }.resume()
    }

    /// GitHub's answer → the version and where its download and signature are.
    static func read(_ data: Data) -> Release? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let tag = json["tag_name"] as? String,
              let page = (json["html_url"] as? String).flatMap(URL.init(string:)) else { return nil }
        let files = (json["assets"] as? [[String: Any]] ?? []).compactMap { ($0["browser_download_url"] as? String).flatMap(URL.init(string:)) }
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, page: page,
                       zip: files.first { $0.pathExtension == "zip" }, signature: files.first { $0.lastPathComponent.hasSuffix(".zip.sig") })
    }

    /// 0.10.0 is newer than 0.9.2.
    static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    static func signed(_ data: Data, by signature: String, key: String = publicKey) -> Bool {
        guard let k = Data(base64Encoded: key), let s = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)),
              let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: k) else { return false }
        return pub.isValidSignature(s, for: data)
    }

    /// Hides this version; the next one shows again.
    func dismiss() { defaults.set(release?.version, forKey: "dismissedUpdate"); phase = .none; release = nil }
    func later() { hidden = true }

    /// Where the app can be replaced: not run straight from a disk image or a quarantined download.
    private static var home: URL? {
        let b = Bundle.main.bundleURL
        guard b.pathExtension == "app", !b.path.contains("/AppTranslocation/"),
              FileManager.default.isWritableFile(atPath: b.deletingLastPathComponent().path) else { return nil }
        return b
    }

    func download() {
        guard let r = release else { return }
        guard let zip = r.zip, let sig = r.signature, let app = Self.home else { NSWorkspace.shared.open(r.page); return }
        phase = .downloading(0)
        URLSession.shared.dataTask(with: sig) { [weak self] data, response, _ in
            guard let self else { return }
            guard (response as? HTTPURLResponse)?.statusCode ?? 200 == 200, let signature = data.flatMap({ String(data: $0, encoding: .utf8) }) else { self.fail("The download didn’t finish, so nothing changed."); return }
            let task = URLSession.shared.downloadTask(with: zip) { file, response, _ in
                guard let file, (response as? HTTPURLResponse)?.statusCode ?? 200 == 200 else { self.fail("The download didn’t finish, so nothing changed."); return }
                guard let data = try? Data(contentsOf: file), Self.signed(data, by: signature), let new = Self.unpack(file, for: r, beside: app) else {
                    self.fail("The download didn’t pass its check, so nothing changed."); return
                }
                DispatchQueue.main.async { self.phase = .ready(new); self.hidden = false }
            }
            self.watch = task.progress.observe(\.fractionCompleted) { p, _ in
                let f = p.fractionCompleted
                DispatchQueue.main.async { if case .downloading = self.phase { self.phase = .downloading(f) } }
            }
            task.resume()
        }.resume()
    }

    private func fail(_ why: String) { DispatchQueue.main.async { self.phase = .failed(why); self.hidden = false } }

    /// Unzips next to the app and makes sure it's Meldryn, whole, and the version it says it is.
    private static func unpack(_ zip: URL, for r: Release, beside app: URL) -> URL? {
        guard let dir = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true) else { return nil }
        var whole = false
        defer { if !whole { try? FileManager.default.removeItem(at: dir) } }   // don't leave a refused copy behind
        guard Git.spawn(["/usr/bin/ditto", "-xk", zip.path, dir.path], env: [:])?.0 == 0 else { return nil }
        let new = dir.appendingPathComponent("Meldryn.app")
        guard let b = Bundle(url: new), b.bundleIdentifier == Bundle.main.bundleIdentifier,
              b.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == r.version, isNewer(r.version, than: current),
              Git.spawn(["/usr/bin/codesign", "--verify", "--deep", "--strict", new.path], env: [:])?.0 == 0 else { return nil }
        whole = true
        return new
    }

    /// Swaps the new app in, then opens it once this one has closed.
    func restart() {
        guard case .ready(let new) = phase, let app = Self.home else { return }
        guard (try? FileManager.default.replaceItemAt(app, withItemAt: new)) != nil else { fail("Couldn’t replace the app, so nothing changed."); return }
        try? FileManager.default.removeItem(at: new.deletingLastPathComponent())
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$2\"", "sh", "\(getpid())", app.path]
        try? p.run()
        NSApp.terminate(nil)
    }
}

/// Above your name in the sidebar, only while there's an update to act on.
struct UpdateNotice: View {
    @Environment(AppModel.self) private var model
    private let updates = Updates.shared

    var body: some View {
        if let r = updates.release, updates.phase != .none, !updates.hidden {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(title).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                    Spacer(minLength: 0)
                    if closes {
                        Button { updates.dismiss() } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.text2).frame(width: 16, height: 16).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help("Hide until the next version")
                    }
                }
                Text(detail(r)).font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true).monospacedDigit()
                switch updates.phase {
                case .available:
                    HStack(spacing: 8) {
                        UpdateButton(label: "Update", primary: true) { updates.download() }
                        UpdateButton(label: "What’s new") { NSWorkspace.shared.open(r.page) }
                    }
                case .downloading(let f): PlanBar(done: Int(f * 100), total: 100)
                case .ready:
                    HStack(spacing: 8) {
                        if !busy { UpdateButton(label: "Restart", primary: true) { updates.restart() } }
                        UpdateButton(label: "Later") { updates.later() }
                    }
                case .failed:
                    HStack(spacing: 8) {
                        UpdateButton(label: "Try again", primary: true) { updates.download() }
                        UpdateButton(label: "Download") { NSWorkspace.shared.open(r.page) }
                    }
                case .none: EmptyView()
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border))
            .padding(12)
            .transition(.opacity)
        }
    }

    /// Restarting would cut off a reply, so it waits for them.
    private var busy: Bool { model.sessions.contains { $0.isWorking || !$0.sideRuns.isEmpty } }
    private var closes: Bool { switch updates.phase { case .available, .failed: true; default: false } }
    private var title: String {
        switch updates.phase {
        case .downloading: "Downloading update"
        case .ready: "Update ready"
        case .failed: "Update didn’t finish"
        default: "Update available"
        }
    }
    private func detail(_ r: Updates.Release) -> String {
        switch updates.phase {
        case .downloading(let f): "Meldryn \(r.version) · \(Int(f * 100))%"
        case .ready: busy ? "You can restart once the replies in progress finish." : "Restart to use Meldryn \(r.version). Your chats stay as they are."
        case .failed(let why): why
        default: "Meldryn \(r.version) is ready to download."
        }
    }
}

private struct UpdateButton: View {
    let label: String
    var primary = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(Fonts.smallStrong).foregroundStyle(primary ? Palette.onColor : Palette.text)
                .padding(.horizontal, 12).frame(height: 28)
                .background(primary ? Palette.accentFill : Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct UpdatesTab: View {
    @Environment(AppModel.self) private var model
    private let updates = Updates.shared
    @AppStorage("checkForUpdates") private var automatic = true

    private let releases = URL(string: "https://github.com/pyrodinger/meldryn/releases")!
    private let history = [
        ("0.3.5", "Chats follow new replies as they arrive. You can dismiss usage warnings and see which plan they belong to. Models use your name less often."),
        ("0.3.4", "Lowering Grok’s access applies straight away. “No tools” messages no longer restart Claude."),
        ("0.3.3", "Chat titles and progress summaries run on your Mac. Models receive less repeated text."),
        ("0.3.2", "Grok usage recovers automatically after a temporary sign-in error."),
        ("0.3.1", "One-click chat continuation, model roles and a smaller profile menu."),
        ("0.3.0", "Chat navigation, profile and shared memory."),
        ("0.2.1", "Team handovers, session links and hourly update checks.")
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Meldryn \(Updates.current)").font(.custom("Geist", size: 16).weight(.medium))
                            Spacer()
                            if updates.note == "Up to date.", !updates.checking, updates.release == nil {
                                Text("Up to date").font(Fonts.small).foregroundStyle(Palette.green)
                                    .padding(.horizontal, 8).frame(height: 22)
                                    .background(Palette.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                        Text(status).font(Fonts.panel).foregroundStyle(Palette.text2)
                        HStack(spacing: 12) {
                            actions
                            Link("View release notes", destination: updates.release?.page ?? releases)
                                .buttonStyle(QuietActionStyle())
                        }
                    }.padding(16)
                }
                PreferenceSwitch(title: "Check for updates automatically", detail: "Check once an hour while Meldryn is open.", on: $automatic)
                Rectangle().fill(Palette.border).frame(height: 1)
                SectionLabel(text: "Release history")
                ForEach(history, id: \.0) { version, detail in
                    PreferenceRow(title: version, detail: detail) {
                        Link("What’s new", destination: releases.appendingPathComponent("tag/v" + version))
                            .buttonStyle(QuietActionStyle()).accessibilityLabel("What’s new in \(version)")
                    }
                }
                Text("You decide when to restart. Active work stays visible during the update.")
                    .font(Fonts.small).foregroundStyle(Palette.text2)
            }.padding(.horizontal, 26).padding(.vertical, 18)
        }
    }

    @ViewBuilder private var actions: some View {
        switch updates.phase {
        case .available:
            UpdateButton(label: "Update", primary: true) { updates.download() }
        case .downloading(let progress):
            PlanBar(done: Int(progress * 100), total: 100).frame(width: 126)
        case .ready:
            UpdateButton(label: "Show in sidebar") {
                updates.check(asked: true)
                model.focusMode = false
                model.sidebarEnabled = true
                model.showSettings = false
            }
        case .failed:
            UpdateButton(label: "Try again", primary: true) { updates.download() }
            UpdateButton(label: "Check now") { updates.check(asked: true) }
        case .none:
            UpdateButton(label: "Check now") { updates.check(asked: true) }.disabled(updates.checking)
        }
    }

    private var status: String {
        if updates.checking { return "Checking…" }
        if let r = updates.release {
            switch updates.phase {
            case .downloading(let f): return "Downloading \(r.version) · \(Int(f * 100))%"
            case .ready: return "\(r.version) is ready. Restart from the sidebar."
            case .failed(let why): return why
            default: return "\(r.version) is available."
            }
        }
        if let note = updates.note, note != "Up to date." { return note }
        guard let date = updates.lastCheck else { return "Not checked yet." }
        return "Last checked \(date.formatted(date: .abbreviated, time: .shortened))."
    }
}

/// Meldryn menu › Check for Updates…
struct CheckForUpdatesItem: View {
    var body: some View {
        Button("Check for Updates…") {
            UserDefaults.standard.set("updates", forKey: "settingsTab")
            AppModel.shared.openSettings()
            Updates.shared.check(asked: true)
        }
    }
}
