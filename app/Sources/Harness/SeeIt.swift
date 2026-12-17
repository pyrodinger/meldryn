import Network
import SwiftUI

/// Under finished work: where to see it. If a page is running on this Mac, or the reply made a picture or a
/// page, there's always something to click, whether or not the model remembered to say so.
struct SeeIt: View {
    @Environment(AppModel.self) private var model
    let text: String
    let steps: [Step]
    var latest = true
    @StateObject private var up = Box(false)

    /// The last page on this Mac the reply mentions, opened or started: its words first, then what it did.
    static func page(_ text: String, _ steps: [Step]) -> URL? {
        for t in [text] + steps.reversed().flatMap({ [$0.detail, $0.output, $0.title] }).compactMap({ $0 }) {
            guard let re = try? NSRegularExpression(pattern: #"https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0)(?::\d+)?[^\s"'<>()\[\]`,\\]*"#) else { return nil }
            let ns = t as NSString
            guard let m = re.matches(in: t, range: NSRange(location: 0, length: ns.length)).last else { continue }
            let s = ns.substring(with: m.range).trimmingCharacters(in: CharacterSet(charactersIn: ".;:!*")).replacingOccurrences(of: "0.0.0.0", with: "localhost")
            if let u = URL(string: s) { return u }
        }
        return nil
    }

    /// Pictures and pages the reply made that it didn't already show or link.
    static func files(_ text: String, _ steps: [Step]) -> [URL] {
        var out: [URL] = []
        for s in steps where s.kind == .edit && !s.failed {
            guard let p = s.detail, ["png", "jpg", "jpeg", "gif", "webp", "svg", "pdf", "html"].contains((p as NSString).pathExtension.lowercased()),
                  !text.contains((p as NSString).lastPathComponent), FileManager.default.fileExists(atPath: p) else { continue }
            let u = URL(fileURLWithPath: p)
            if !out.contains(u) { out.append(u) }
        }
        return Array(out.suffix(3))
    }

    private var worked: Bool { steps.contains { [.edit, .command, .browser].contains($0.kind) } }

    var body: some View {
        let page = latest && worked ? Self.page(text, steps) : nil
        let files = Self.files(text, steps)
        VStack(alignment: .leading, spacing: 6) {
            if let page, up.value {
                row(shot, title: "See it", detail: (page.host() ?? "") + (page.port.map { ":\($0)" } ?? "") + (page.path() == "/" ? "" : page.path())) {
                    guard let s = model.selected else { return }
                    Browser.tab(for: s).open(page.absoluteString); model.openPanel(.browser)
                }
            }
            ForEach(files, id: \.self) { f in
                row(nil, title: "See it", detail: f.lastPathComponent) { NSWorkspace.shared.open(f) }
            }
        }
        // Only offered while something answers there.
        .task(id: page) { up.value = false; if let page { up.value = await Self.answers(page) } }
    }

    /// The last picture taken of the page while working on it.
    private var shot: NSImage? { steps.last { $0.kind == .browser && $0.image != nil }?.image.flatMap(NSImage.init(contentsOfFile:)) }

    private func row(_ image: NSImage?, title: String, detail: String, _ open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 10) {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).frame(width: 72, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 4)).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.border))
                } else {
                    Image(systemName: "globe").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.text2).frame(width: 16)
                }
                Text(title).font(Fonts.panel.weight(.medium)).foregroundStyle(Palette.text)
                Text(detail).font(Fonts.small).foregroundStyle(Palette.text3).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Text("Open").font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.text3)
            }
            .padding(.leading, image == nil ? 12 : 6).padding(.trailing, 12).frame(minHeight: image == nil ? 36 : 56)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).hand().help("Open \(detail)")
    }

    /// Whether something is listening there. One quick knock; nothing is loaded.
    static func answers(_ u: URL) async -> Bool {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: u.port ?? (u.scheme == "https" ? 443 : 80))) else { return false }
        let c = NWConnection(host: NWEndpoint.Host(u.host() ?? "localhost"), port: port, using: .tcp)
        let found: Bool = await withCheckedContinuation { k in
            var over = false
            let end = { (ok: Bool) in if !over { over = true; k.resume(returning: ok) } }
            c.stateUpdateHandler = { s in
                switch s { case .ready: end(true); case .failed, .waiting, .cancelled: end(false); default: break }
            }
            c.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { end(false) }
        }
        c.cancel()
        return found
    }
}
