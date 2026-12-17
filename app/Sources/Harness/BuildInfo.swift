import AppKit

/// Which build this is, stamped when the app is packaged. Run from source there's no stamp, and it says so.
enum BuildInfo {
    private static func info(_ k: String) -> String? { (Bundle.main.object(forInfoDictionaryKey: k) as? String).flatMap { $0.isEmpty ? nil : $0 } }
    static var version: String { info("CFBundleShortVersionString") ?? "source" }
    /// "Built 16 Dec 2026 at 22:11 · 141dc9d with local changes"
    static var line: String {
        guard let at = info("MeldrynBuilt").flatMap({ ISO8601DateFormatter().date(from: $0) }) else { return "Unpackaged build" }
        return "Built \(at.formatted(date: .abbreviated, time: .shortened))" + (info("MeldrynRevision").map { " · \($0)" } ?? "")
    }
    static func about() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(string: line, attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])])
    }
}
