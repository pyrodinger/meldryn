import AVFoundation
import class AVKit.AVPlayerView
import AppKit
import SwiftUI

@MainActor func previewParity(work: URL) {
    let page = URL(string: "http://localhost:4217/")!
    let start = Step(id: "start", kind: .command, tool: "shell", title: "Run", detail: "npm run dev",
                     output: "Local: \(page.absoluteString)", done: true)
    func auto(_ text: String, step: Step? = nil, current: URL? = nil) -> URL? {
        LocalPreview.automatic([ChatMessage(author: .you, text: "Build the checkout"),
                                ChatMessage(author: .claude, text: text, steps: step.map { [$0] })], current: current)
    }
    let link = "Ready [here](\(page.absoluteString))"
    check("Preview · the running server opens only with matching evidence",
          auto(link, step: start) == page && auto(link) == nil && auto(link, current: page) == page &&
          auto(link, step: start, current: URL(string: "https://example.com")) == nil, "")
    var failed = start
    failed.failed = true
    check("Preview · failed tools and unverified paths stay manual",
          auto(link, step: failed) == nil && auto("http://localhost:4217/delete", step: start) == nil &&
          auto("http://localhost:4217/?reset=yes", step: start) == nil && auto("http://localhost:4218/", step: start) == nil, "")
    let ready = ChatMessage(author: .claude, text: link, steps: [start])
    check("Preview · don't auto-open after a linked request or an explicit opt-out",
          LocalPreview.automatic([ChatMessage(author: .you, text: "Build it, don't open it"), ready], current: nil) == nil &&
          LocalPreview.automatic([ChatMessage(author: .you, text: "Build it"), ready,
                                  ChatMessage(author: .you, text: "Test it", linked: true), ready], current: nil) == nil, "")
    check("Preview · only real loopback web hosts qualify",
          ["http://localhost.evil.example:8080", "http://127.0.0.1@host.example", "http://localhost:65536",
           "https://host.example/http://localhost:4217", "http://localhost:4217/show.mp4"].allSatisfy { SeeIt.page($0, []) == nil } &&
          SeeIt.page("http://[::1]:4217/shop", [])?.path == "/shop" &&
          SeeIt.page("http://0.0.0.0:4217/0.0.0.0", [])?.path == "/0.0.0.0", "")
    check("Preview · generic, video and page requests don't demand a screenshot",
          ["Show me", "Show me a video", "Preview localhost", "Resend the link", "No screenshots"].allSatisfy {
              ClaudeEngine.reminder(for: $0) == nil && CodexEngine.reminders($0).isEmpty
          } && ClaudeEngine.reminder(for: "Send a screenshot")?.contains("defaultScale 2") == true, "")

    let movie = work.appendingPathComponent("sample file.mp4")
    let url = "https://example.invalid/watch.MOV?signature=12"
    let remote = VideoResults("[Watch](\(url))", folder: work)
    check("Preview · a video link becomes a card, but a normal page stays a link",
          remote.urls.first?.absoluteString == url && remote.text.isEmpty &&
          VideoResults("[Page](https://example.invalid/watch)", folder: work).urls.isEmpty &&
          VideoResults("[No](ftp://example.invalid/demo.mp4)", folder: work).urls.isEmpty, "")
    let unavailable = "[Missing](missing.mp4)"
    check("Preview · missing files and code examples keep their original text",
          VideoResults(unavailable, folder: work).text == unavailable &&
          VideoResults("~~~\n\(url)\n~~~", folder: work).urls.isEmpty, "")

    // A real, silent, half-second clip. Exercise the decoder without showing a window.
    var result: Bool?
    var played = false
    Task { @MainActor in
        do {
            let writer = try AVAssetWriter(outputURL: movie, fileType: .mp4)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 90
            ])
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
            writer.add(input)
            var buffer: CVPixelBuffer?
            guard CVPixelBufferCreate(nil, 160, 90, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess,
                  let buffer, writer.startWriting() else { result = false; return }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let pixels = CVPixelBufferGetBaseAddress(buffer) { memset(pixels, 0, CVPixelBufferGetDataSize(buffer)) }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            writer.startSession(atSourceTime: .zero)
            guard adaptor.append(buffer, withPresentationTime: .zero) else { result = false; return }
            writer.endSession(atSourceTime: CMTime(value: 1, timescale: 2))
            input.markAsFinished()
            await writer.finishWriting()
            let poster = await VideoPreview.thumbnail(movie)
            let playable = try await AVURLAsset(url: movie).load(.isPlayable)
            let player = AVPlayer(url: movie)
            player.isMuted = true
            player.play()
            for _ in 0..<60 {
                try await Task.sleep(for: .milliseconds(40))
                if player.currentTime().seconds > 0 { played = true; break }
            }
            player.pause()
            result = writer.status == .completed && poster?.width == 160 && playable
        } catch { result = false }
    }
    let until = Date().addingTimeInterval(10)
    while result == nil && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    check("Preview · AVFoundation decodes a real local video and generates its poster", result == true, "")
    check("Preview · native playback advances without opening an external player", played, "")
    videoLayerParity(movie: movie, work: work)
    let mixed = VideoResults("Ready.\n[Watch](sample%20file.mp4)\n[Again](\(movie.absoluteString))", folder: work)
    check("Preview · duplicate absolute and relative movie links yield one card",
          mixed.text == "Ready." && mixed.urls == [movie.standardizedFileURL], mixed.text)
    let step = Step(id: "movie", kind: .edit, tool: "Write", title: "Saved", detail: movie.lastPathComponent, done: true)
    let canonical = movie.standardizedFileURL
    check("Preview · edited videos resolve against the chat folder", SeeIt.files("", [step], folder: work) == [canonical], "")
    var export = start
    export.output = "Output #0, mp4, to '\(movie.path)':"
    check("Preview · a finished export can supply the card even without a reply link",
          SeeIt.files("", [export], folder: work) == [canonical] &&
          SeeIt.files("", [step, export], folder: work) == [canonical] &&
          VideoResults(movie.path, folder: work).urls == [canonical] &&
          VideoResults.exports("Input #0, mp4, from '\(movie.path)':", folder: work).isEmpty, "")
}

/// Exercise the chat presentation path. AVPlayer alone does not instantiate
/// the view that crashed when a user opened a video.
@MainActor private func videoLayerParity(movie: URL, work: URL) {
    let host = NSHostingView(rootView: AnyView(EmptyView()))
    let frame = NSRect(x: 0, y: 0, width: 640, height: 400)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.contentView = host
    defer { window.contentView = nil }

    func playerView(in view: NSView) -> AVPlayerView? {
        if let player = view as? AVPlayerView { return player }
        for child in view.subviews {
            if let player = playerView(in: child) { return player }
        }
        return nil
    }
    func waitFor(_ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(3)
        repeat {
            host.layoutSubtreeIfNeeded()
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        } while Date() < end
        return false
    }
    func open(_ url: URL) {
        host.rootView = AnyView(VideoLayer(url: url) {}.id(url))
    }
    for pass in 1...2 {
        open(movie)
        let advanced = waitFor { (playerView(in: host)?.player?.currentTime().seconds ?? 0) > 0 }
        let view = playerView(in: host)
        let player = view?.player
        check("Preview · chat player opens and plays offscreen (\(pass))",
              advanced && view?.controlsStyle == .floating && !window.isVisible, "")
        host.rootView = AnyView(EmptyView())
        check("Preview · closing chat player releases the clip (\(pass))",
              player != nil && waitFor { view?.player == nil && player?.currentItem == nil && player?.rate == 0 }, "")
    }
    let invalid = work.appendingPathComponent("invalid.mp4")
    try? Data("not a movie".utf8).write(to: invalid)
    open(invalid)
    let mounted = waitFor { playerView(in: host) != nil }
    check("Preview · a broken movie retires its player without opening a window",
          mounted && waitFor { playerView(in: host) == nil } && !window.isVisible, "")
    host.rootView = AnyView(EmptyView())
}
