import ImageIO
import Network
import SwiftUI

/// Under finished work: where to see it. If a page is running on this Mac, or the reply made a picture or a
/// page, there's always something to click, whether or not the model remembered to say so.
struct SeeIt: View {
    @Environment(AppModel.self) private var model
    let text: String
    let steps: [Step]
    var latest = true
    var shown: Set<String> = []   // pictures already on screen beside this
    var above: CGFloat = 0        // space over it, only when there's something to show
    @StateObject private var up = Box(false)

    private static let local = try! NSRegularExpression(pattern: #"https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0)(?::\d+)?[^\s"'<>()\[\]`,\\]*"#)

    /// The last page on this Mac the reply mentions, opened or started: its words first, then what it did.
    static func page(_ text: String, _ steps: [Step]) -> URL? {
        for t in [text] + steps.reversed().flatMap({ [$0.detail, $0.output, $0.title] }).compactMap({ $0 }) where t.contains("://") {
            let ns = t as NSString
            guard let m = local.matches(in: t, range: NSRange(location: 0, length: ns.length)).last else { continue }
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
        let files = Self.files(text, steps).filter { !shown.contains($0.path) }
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
        .padding(.top, page != nil && up.value || !files.isEmpty ? above : 0)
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

/// The pictures a piece of work made, so nobody has to ask to see them.
struct MadePicture: Equatable {
    var path: String
    var alt: String
    var shown = false   // the reply itself shows it
    var wide = false    // a screen rather than a phone, sharp enough to fill the chat

    private static let ending = try! NSRegularExpression(pattern: #"\.(?:png|jpe?g|gif|heic|webp|tiff|bmp)(?![A-Za-z0-9])"#, options: .caseInsensitive)
    private static let cd = try! NSRegularExpression(pattern: #"(?:^|[;&(\n])\s*cd\s+("[^"]+"|'[^']+'|(?:\\ |[^\s;&)])+)"#)
    private static let link = try! NSRegularExpression(pattern: #"\[([^\]\n]+)\]\(<?([^)>\n]+)>?\)"#)

    /// Keep the latest illustrated reply for each step. Then the ones that
    /// were only linked, named or made by a command, newest first, if they date from this work (`since`).
    /// Looks at the disk, so not for use while drawing.
    static func all(in replies: [ChatMessage], since: Date?, folder: URL? = nil, except: [String] = []) -> [MadePicture] {
        var out: [MadePicture] = [], seen = Set(except.map(PathLink.real)), kept: [String] = [], illustrated = Set<UUID?>()
        for m in replies.reversed() where m.text.contains("![") {
            var any = false
            for case let .image(p, alt) in Markdown.parse(m.text) {
                let path = PathLink.real(p.hasPrefix("file://") ? URL(string: p)?.path ?? p : p)
                guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) else { continue }
                any = true
                guard seen.insert(path).inserted else { continue }
                if !illustrated.contains(m.step), !kept.contains(where: { same($0, path) }) {
                    out.append(.init(path: path, alt: alt, shown: true))
                    kept.append(path)
                }
            }
            if any { illustrated.insert(m.step) }
        }
        func add(_ path: String, _ alt: String? = nil) {
            guard let since, seen.insert(path).inserted, fresh(path, since), !kept.contains(where: { same($0, path) }) else { return }
            kept.append(path)
            out.append(.init(path: path, alt: alt ?? (path as NSString).lastPathComponent))
        }
        for m in replies.reversed() where since != nil {
            let names = labels(m.text)
            for p in paths(in: m.text, from: [folder]) { add(p, names[(p as NSString).lastPathComponent]) }
            for s in (m.steps ?? []).reversed() where !s.failed {
                var found: [String] = []
                if s.kind == .edit, let d = s.detail { found = paths(in: "\"" + d + "\"", from: [folder]) }
                if s.kind == .command {
                    let cmd = s.detail ?? ""
                    if cmd.hasPrefix("git ") { continue }   // lists files it moved, not ones it made
                    let from = [folder] + into(cmd, folder)
                    found = paths(in: cmd, from: from) + paths(in: s.output ?? "", from: from)
                }
                for p in found where !scratch(p, in: folder) {
                    // Icons and swatches stay out.
                    if let z = size(p), min(z.width, z.height) >= 120 { add(p) }
                }
            }
        }
        return out.map { p in
            var p = p
            if let z = size(p.path) { p.wide = z.width >= 1000 && z.width > z.height }
            return p
        }
    }

    /// Picture files a text names that are on this Mac. Names may hold spaces, so from each ".png" it looks back for
    /// the longest path that's really there.
    static func paths(in text: String, from folders: [URL?]) -> [String] {
        var out: [String] = [], looks = 0
        func there(_ raw: String) -> String? {
            let p = raw.replacingOccurrences(of: "\\ ", with: " ")
            let tries = p.hasPrefix("/") || p.hasPrefix("~") ? [PathLink.real(p)] : folders.compactMap { $0?.appendingPathComponent(p).standardizedFileURL.path }
            looks += tries.count
            return tries.first { FileManager.default.fileExists(atPath: $0) }
        }
        let ns = text as NSString
        var from = 0
        for m in ending.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let end = NSMaxRange(m.range)
            let line = ns.lineRange(for: NSRange(location: m.range.location, length: 0)).location
            let start = max(from, line, end - 600); from = end
            guard looks < 600 else { break }
            let part = Array(ns.substring(with: NSRange(location: start, length: end - start)))
            var starts: [Int] = []
            let next = end < ns.length ? Character(UnicodeScalar(ns.character(at: end)) ?? " ") : " "
            if "\"'`".contains(next), let q = part.lastIndex(of: next) { starts = [q + 1] }
            for i in part.indices where part[i] == "/" || part[i] == "~" {
                if i == 0 || part[i - 1].isWhitespace || "\"'`(<[=:,|".contains(part[i - 1]) || i > 1 && part[i] == "/" && part[i - 1] == "/" && part[i - 2] == ":" { starts.append(i) }
            }
            starts.append((part.lastIndex { $0.isWhitespace || "\"'`(<[=,|".contains($0) } ?? -1) + 1)
            for i in starts.prefix(8) where i < part.count {
                if let p = there(String(part[i...])) { if !out.contains(p) { out.append(p) }; break }
            }
        }
        return out
    }

    /// The folders a command moved into, for the names it wrote relative to them.
    private static func into(_ cmd: String, _ folder: URL?) -> [URL?] {
        let ns = cmd as NSString
        return cd.matches(in: cmd, range: NSRange(location: 0, length: ns.length)).prefix(3).map { m in
            let p = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")).replacingOccurrences(of: "\\ ", with: " ")
            return p.hasPrefix("/") || p.hasPrefix("~") ? URL(fileURLWithPath: (p as NSString).expandingTildeInPath) : folder?.appendingPathComponent(p)
        }
    }

    /// "[The checkout](shots/checkout.png)": its words, by file name.
    private static func labels(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        let ns = text as NSString
        for m in link.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let p = ns.substring(with: m.range(at: 2))
            out[((p.removingPercentEncoding ?? p) as NSString).lastPathComponent] = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "`", with: "")
        }
        return out
    }

    private static func fresh(_ path: String, _ since: Date) -> Bool {
        let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        return [v?.contentModificationDate, v?.creationDate].contains { $0.map { $0 >= since } ?? false }
    }

    /// The same picture saved twice.
    private static func same(_ a: String, _ b: String) -> Bool {
        let size = { (p: String) in (try? FileManager.default.attributesOfItem(atPath: p)[.size]) as? Int }
        return size(a) == size(b) && FileManager.default.contentsEqual(atPath: a, andPath: b)
    }

    /// Made along the way, going by where it is or what it's called. Where the project itself sits doesn't count.
    static func scratch(_ path: String, in folder: URL?) -> Bool {
        let path = URL(fileURLWithPath: path).standardizedFileURL.path   // /private/tmp and /tmp are one place
        let home = folder.map { $0.standardizedFileURL.path + "/" } ?? ""
        let inside = !home.isEmpty && path.hasPrefix(home)
        let parts = (inside ? String(path.dropFirst(home.count)) : path).lowercased().split(separator: "/")
        let places: Set<Substring> = ["tmp", "temp", "scratch", "scratchpad", "cache", "caches", "node_modules", "build", "dist", "target", "deriveddata", "coverage", "test-results", "__snapshots__"]
        let words: Set<Substring> = ["tmp", "temp", "scratch", "debug", "diff", "crop", "cropped", "draft", "wip", "probe", "baseline", "thumb", "mask"]
        return parts.dropLast().contains { places.contains($0) || $0.hasPrefix(".") } || !inside && path.hasPrefix("/var/folders/")
            || (parts.last ?? "").split(whereSeparator: { !$0.isLetter }).contains { words.contains($0) }
    }

    /// In pixels. Reads only the file's header; nil when it isn't a picture.
    private static func size(_ path: String) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: w, height: h)
    }

    /// What was found for a message, so a row that comes back on screen keeps its height.
    private static var known: [UUID: [MadePicture]] = [:]
    static func known(_ id: UUID) -> [MadePicture] { known[id] ?? [] }
    @MainActor static func find(_ id: UUID, _ look: @escaping () -> [MadePicture]) async -> [MadePicture] {
        let found = await Task.detached(priority: .userInitiated, operation: look).value
        known[id] = found
        return found
    }
}

/// A small picture on a folded row. Click to see it whole.
struct Thumb: View {
    let picture: MadePicture
    @StateObject private var image = Box<NSImage?>(nil)

    var body: some View {
        Button { PictureViewer.show(URL(fileURLWithPath: picture.path)) } label: {
            ZStack {
                Palette.surface2
                if let i = image.value { Image(nsImage: i).resizable().interpolation(.high).aspectRatio(contentMode: .fill).frame(width: 72, height: 44, alignment: .top) }
            }
            .frame(width: 72, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 4)).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).hand().help(picture.alt).accessibilityLabel(picture.alt.isEmpty ? "Picture" : picture.alt)
        .task(id: picture.path) { image.value = await Self.small(picture.path) }
    }

    /// Read at the size it's drawn, away from the screen's own work.
    private static func small(_ path: String) async -> NSImage? {
        await Task.detached(priority: .utility) {
            let url = URL(fileURLWithPath: path)
            let how = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 360] as [CFString: Any]
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let c = CGImageSourceCreateThumbnailAtIndex(src, 0, how as CFDictionary) else { return NSImage(contentsOf: url) }
            return NSImage(cgImage: c, size: .zero)
        }.value
    }
}
