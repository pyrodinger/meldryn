import AVFoundation
import class AVKit.AVPlayerView
import Combine
import SwiftUI

/// Leave prose and code intact. A standalone video link becomes a playable card.
struct VideoResults {
    var text: String
    var urls: [URL] = []

    private static let extensionPattern = VideoPreview.extensions.sorted().joined(separator: "|")
    private static let candidate = try! NSRegularExpression(pattern: #"(?i)\.(?:\#(extensionPattern))\b"#)
    private static let links = try! NSRegularExpression(
        pattern: #"(?i)!?\[[^\]\n]*\]\(\s*<?([^>\n]+?)>?\s*\)(?=[\s.,!;:]|$)|\x60([^\x60]+)\x60|(?:^|[\s<\"'(])([^\s\x60<>\"'()\[\]]+\.(?:\#(extensionPattern))(?:[?#][^\s<>\"'()\[\]]*)?)(?=[\s.,!;:>)]|$)"#)

    init(_ source: String, folder: URL) {
        text = source
        guard source.contains("."), Self.candidate.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) != nil else { return }
        var fence: String?
        var lines: [String] = []
        for line in source.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let marker = String(trimmed.prefix(3))
            if marker == "```" || marker == "~~~" {
                if fence == nil { fence = marker } else if fence == marker { fence = nil }
                lines.append(line)
                continue
            }
            guard fence == nil else { lines.append(line); continue }
            if (trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") || trimmed.hasPrefix("./")),
               let url = Self.resolve(trimmed, folder: folder) {
                if !urls.contains(url) { urls.append(url) }
                continue
            }
            var standalone = false
            let string = trimmed as NSString
            for match in Self.links.matches(in: trimmed, range: NSRange(location: 0, length: string.length)) {
                guard let index = (1..<match.numberOfRanges).first(where: { match.range(at: $0).location != NSNotFound }),
                      let url = Self.resolve(string.substring(with: match.range(at: index)), folder: folder) else { continue }
                if !urls.contains(url) { urls.append(url) }
                if match.range.length == string.length { standalone = true }
            }
            if !standalone { lines.append(line) }
        }
        if !urls.isEmpty { text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    static func resolve(_ raw: String, folder: URL) -> URL? {
        let url: URL
        if raw.contains("://") {
            guard let parsed = URL(string: raw) else { return nil }
            url = parsed
        } else {
            guard !raw.hasPrefix("//"), !raw.contains(":"),
                  VideoPreview.extensions.contains((raw as NSString).pathExtension.lowercased()) else { return nil }
            let path = PathLink.real(raw)
            url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path.removingPercentEncoding ?? path)
        }
        guard VideoPreview.supports(url) else { return nil }
        guard url.isFileURL else { return url }
        let file = url.standardizedFileURL
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return file
    }

    /// Only credit explicit exports. Command lines and listings can also name inputs.
    static func exports(_ output: String, folder: URL) -> [URL] {
        guard output.contains("."), candidate.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)) != nil else { return [] }
        let root = folder.resolvingSymlinksInPath().path + "/"
        return output.split(separator: "\n").compactMap { line -> URL? in
            let text = String(line)
            guard let prefix = text.range(of: #"(?i)^\s*(?:(?:saved|exported|wrote|rendered)(?: (?:video|movie|clip))?(?: (?:to|as))?[: ]+|output #\d+,.*? to )"#, options: .regularExpression),
                  let file = resolve(String(text[prefix.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " \t'\"\u{60}:")), folder: folder),
                  file.isFileURL, file.resolvingSymlinksInPath().path.hasPrefix(root) else { return nil }
            return file
        }
    }
}

struct VideoPreview: View {
    let url: URL
    @StateObject private var poster = Box<NSImage?>(nil)
    static let requested = Notification.Name("Meldryn.showVideo")
    static let extensions: Set<String> = ["mp4", "m4v", "mov", "webm", "mkv", "avi", "m3u8"]

    static func supports(_ url: URL) -> Bool {
        guard extensions.contains(url.pathExtension.lowercased()), url.user == nil, url.password == nil else { return false }
        if url.isFileURL { return url.host == nil || url.host == "" || url.host == "localhost" }
        return ["http", "https"].contains(url.scheme?.lowercased()) && url.host?.isEmpty == false
    }

    static func show(_ url: URL) {
        guard supports(url) else { return }
        NotificationCenter.default.post(name: requested, object: url)
    }

    // Never request a remote video or playlist merely because a chat became visible.
    static func thumbnail(_ url: URL) async -> CGImage? {
        guard url.isFileURL, supports(url), url.pathExtension.lowercased() != "m3u8" else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 540)
        return try? await generator.image(at: .zero).image
    }

    var body: some View {
        Button { Self.show(url) } label: {
            ZStack {
                Color.black
                if let image = poster.value { Image(nsImage: image).resizable().scaledToFit() }
                Image(systemName: "play.fill").font(.system(size: 19)).foregroundStyle(.white)
                    .padding(16).background(.black.opacity(0.58), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.32)))
            }
            .overlay(alignment: .bottomLeading) {
                Text(url.lastPathComponent).font(Fonts.smallStrong).foregroundStyle(.white)
                    .lineLimit(1).truncationMode(.middle).padding(.horizontal, 9).padding(.vertical, 5)
                    .background(.black.opacity(0.65), in: Capsule()).padding(10)
            }
            .aspectRatio(16 / 9, contentMode: .fit).frame(maxWidth: 460)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
        }
        .buttonStyle(.plain).hand().accessibilityLabel("Play \(url.lastPathComponent)")
        .task(id: url) {
            poster.value = nil
            if let image = await Self.thumbnail(url), !Task.isCancelled { poster.value = NSImage(cgImage: image, size: .zero) }
        }
    }
}

/// Use AVKit directly. On affected macOS builds the SwiftUI VideoPlayer
/// bridge aborts while resolving its superclass, before a movie can load.
private struct InlineMovieView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}

/// Mounted inside the chat only after Play. Closing or switching chats stops playback.
struct VideoLayer: View {
    let url: URL
    let close: () -> Void
    @StateObject private var player = Box(AVPlayer())
    @StateObject private var failed = Box(false)
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(url.lastPathComponent).font(Fonts.bodyStrong).lineLimit(1).truncationMode(.middle)
                Spacer()
                if url.isFileURL {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "folder") }
                        .help("Show in Finder")
                }
                Button(action: close) { Image(systemName: "xmark").frame(width: 28, height: 28) }
                    .keyboardShortcut(.cancelAction).accessibilityLabel("Close video")
            }.buttonStyle(.plain)
            if failed.value {
                Text("This video couldn’t be played.").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                InlineMovieView(player: player.value)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .foregroundStyle(Palette.text).padding(20).background(Palette.bg)
        .focusable().focusEffectDisabled().focused($focused)
        .onAppear {
            focused = true
            let item = AVPlayerItem(url: url)
            player.value.replaceCurrentItem(with: item)
            player.value.play()
        }
        .onReceive(player.value.publisher(for: \.currentItem).compactMap { $0 }.map { $0.publisher(for: \.status) }.switchToLatest().receive(on: RunLoop.main)) {
            let error = $0 == .failed
            if failed.value != error { failed.value = error }
        }
        .onDisappear { player.value.pause(); player.value.replaceCurrentItem(with: nil) }
        .accessibilityAddTraits(.isModal)
    }
}
