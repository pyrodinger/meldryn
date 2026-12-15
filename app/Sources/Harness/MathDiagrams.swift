import AppKit
import SwiftUI
import WebKit

/// Draws math (KaTeX) and diagrams (Mermaid) to images with one hidden web view, made the first
/// time a reply needs it. Each drawing is kept, so it's made once per text and look.
@MainActor
final class WebDrawer: NSObject, ObservableObject, WKNavigationDelegate {
    static let shared = WebDrawer()
    enum Kind: String { case inline, block, diagram }

    struct Key: Hashable { let kind: Kind; let src: String; let dark: Bool }
    @Published private(set) var images: [Key: NSImage] = [:]
    @Published private(set) var failed: Set<Key> = []

    private var web: WKWebView?
    private var window: NSWindow?
    private var ready = false
    private var queue: [Key] = []
    private var busy = false

    func image(_ k: Key) -> NSImage? {
        if let i = images[k] { return i }
        if !failed.contains(k), !queue.contains(k) { queue.append(k); pump() }
        return nil
    }

    private func setUp() {
        guard web == nil, let dir = Bundle.main.resourceURL?.appendingPathComponent("Web") else { return }
        let w = WKWebView(frame: NSRect(x: 0, y: 0, width: 1400, height: 2400))
        w.setValue(false, forKey: "drawsBackground")
        w.navigationDelegate = self
        // A window that's never shown: snapshots need the view to live in one.
        let win = NSWindow(contentRect: w.frame, styleMask: .borderless, backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = w
        window = win; web = w
        let html = """
        <!doctype html><html><head><meta charset="utf-8">
        <link rel="stylesheet" href="katex.min.css">
        <style>html,body{margin:0;background:transparent}#out{display:inline-block;padding:2px 1px;font-family:Geist,-apple-system,sans-serif}
        .katex{font-size:1.12em}.katex-display{margin:0}</style>
        <script src="katex.min.js"></script><script src="mermaid.min.js"></script></head>
        <body><div id="out"></div><script>
        let n=0;
        async function draw(kind, src, dark, color){
          const el=document.getElementById('out'); el.innerHTML=''; el.style.color=color; el.style.fontSize=(kind==='inline'?14:16)+'px';
          if(kind==='diagram'){
            // Harness's own colours, not Mermaid's stock themes.
            const v = dark
              ? {background:'transparent', primaryColor:'#1E2126', primaryBorderColor:'#5E6677', primaryTextColor:'#ECEDEF', secondaryColor:'#16181C', tertiaryColor:'#16181C', lineColor:'#A1A4AB', textColor:'#ECEDEF', mainBkg:'#1E2126', nodeBorder:'#5E6677', clusterBkg:'#16181C', clusterBorder:'#262930', edgeLabelBackground:'#0E0F12', actorBkg:'#1E2126', actorBorder:'#5E6677', actorTextColor:'#ECEDEF', signalColor:'#A1A4AB', signalTextColor:'#ECEDEF', noteBkgColor:'#14243D', noteTextColor:'#ECEDEF', noteBorderColor:'#3D8BFF'}
              : {background:'transparent', primaryColor:'#F7F7F9', primaryBorderColor:'#89899E', primaryTextColor:'#111214', secondaryColor:'#EDEDF0', tertiaryColor:'#EDEDF0', lineColor:'#5B5F68', textColor:'#111214', mainBkg:'#F7F7F9', nodeBorder:'#89899E', clusterBkg:'#F5F5F7', clusterBorder:'#E3E3E8', edgeLabelBackground:'#FFFFFF', actorBkg:'#F7F7F9', actorBorder:'#89899E', actorTextColor:'#111214', signalColor:'#5B5F68', signalTextColor:'#111214', noteBkgColor:'#E7F0FD', noteTextColor:'#111214', noteBorderColor:'#1163DF'};
            v.fontFamily='Geist, -apple-system, sans-serif'; v.fontSize='14px';
            mermaid.initialize({startOnLoad:false, theme:'base', themeVariables:v, securityLevel:'strict'});
            const {svg}=await mermaid.render('d'+(n++), src); el.innerHTML=svg;
          } else {
            katex.render(src, el, {displayMode: kind==='block', throwOnError:true, output:'html'});
          }
          // Wait for KaTeX's fonts and a painted frame, or the drawing comes out half-made.
          await document.fonts.ready;
          await new Promise(r=>setTimeout(r, 30));
          const r=el.getBoundingClientRect(); return [Math.ceil(r.right)+2, Math.ceil(r.bottom)+2];
        }
        </script></body></html>
        """
        w.loadHTMLString(html, baseURL: dir)
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in self.ready = true; self.pump() }
    }

    private func pump() {
        if web == nil { setUp(); return }
        guard ready, !busy, !queue.isEmpty, let web else { return }
        busy = true
        let k = queue.removeFirst()
        // A drawing that never finishes gives up after 5s, so it can't hold up the rest.
        var finished = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, !finished else { return }
            finished = true; self.failed.insert(k); self.busy = false; self.pump()
        }
        let color = k.dark ? "#ECEDEF" : "#111214"
        web.callAsyncJavaScript("return await draw(kind, src, dark, color)", arguments: ["kind": k.kind.rawValue, "src": k.src, "dark": k.dark, "color": color],
                                in: nil, in: .page) { [weak self] result in
            guard let self, !finished else { return }
            guard case let .success(v) = result, let size = v as? [Double], size.count == 2, size[0] > 0, size[1] > 0 else {
                finished = true; self.failed.insert(k); self.busy = false; self.pump(); return
            }
            let config = WKSnapshotConfiguration()
            config.rect = CGRect(x: 0, y: 0, width: size[0], height: size[1])
            config.afterScreenUpdates = true
            web.takeSnapshot(with: config) { image, _ in
                guard !finished else { return }
                finished = true
                if let image { self.images[k] = image } else { self.failed.insert(k) }
                self.busy = false
                self.pump()
            }
        }
    }
}

// MARK: Views

/// Math on its own line.
struct MathBlock: View {
    let src: String
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var drawer = WebDrawer.shared

    var body: some View {
        let key = WebDrawer.Key(kind: .block, src: src, dark: scheme == .dark)
        Group {
            if let img = drawer.image(key) {
                Image(nsImage: img).fixedSize()
            } else {
                Text(src).font(Fonts.mono).foregroundStyle(Palette.text2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .textSelection(.enabled)
        .contextMenu { Button("Copy LaTeX") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(src, forType: .string) } }
        .help(src)
    }
}

/// A Mermaid diagram, drawn; Code shows what the model wrote.
struct DiagramBlock: View {
    let src: String
    var live = false
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var drawer = WebDrawer.shared
    @StateObject private var showCode = Box(false)

    var body: some View {
        let key = WebDrawer.Key(kind: .diagram, src: src, dark: scheme == .dark)
        let img = live ? nil : drawer.image(key)
        let broken = drawer.failed.contains(key)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Diagram").font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                Spacer()
                if !broken && !live {
                    QuietButton(icon: nil, label: showCode.value ? "Diagram" : "Code", color: Palette.text) { showCode.value.toggle() }
                }
                CopyButton(text: { src })
            }
            .padding(.leading, 12).padding(.trailing, 8).frame(height: 40)
            Rectangle().fill(Palette.border).frame(height: 1)
            if let img, !showCode.value {
                // Centred; a diagram wider than the reply shrinks to fit.
                Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(maxWidth: img.size.width)
                    .padding(16)
                    .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if broken && !showCode.value { Text("This diagram has a mistake in it, so here's its code.").font(Fonts.small).foregroundStyle(Palette.text3) }
                    Text(src).font(Fonts.mono).foregroundStyle(Palette.text2).textSelection(.enabled)
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }
}

/// A paragraph with $math$ in it: text and drawn math on one line, the way the reply reads.
struct MathText: View {
    let text: String
    let styled: (String) -> AttributedString
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var drawer = WebDrawer.shared

    var body: some View {
        Self.pieces(text).reduce(Text("")) { acc, piece in
            switch piece {
            case let .text(s): return acc + Text(styled(s))
            case let .math(m):
                if let img = drawer.image(.init(kind: .inline, src: m, dark: scheme == .dark)) {
                    return acc + Text(Image(nsImage: img)).baselineOffset(-max(0, img.size.height - 16) / 2 - 3)
                }
                return acc + Text(m).font(Fonts.mono).foregroundStyle(Palette.text2)
            }
        }
    }

    enum Piece { case text(String), math(String) }
    private static let inlineMath = try! NSRegularExpression(pattern: #"(?<![\\$\w])\$(?![\s$])([^$\n]+?)(?<![\s\\])\$(?![\w$])|\\\((.+?)\\\)"#)

    static func hasMath(_ s: String) -> Bool { (s.contains("$") || s.contains("\\(")) && inlineMath.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    static func pieces(_ s: String) -> [Piece] {
        var out: [Piece] = [], last = s.startIndex
        // Math inside `code` stays code.
        let code = (try? NSRegularExpression(pattern: "`[^`]*`"))?.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s) } ?? []
        for m in inlineMath.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let r = Range(m.range, in: s), !code.contains(where: { $0.overlaps(r) }) else { continue }
            let inner = Range(m.range(at: 1), in: s) ?? Range(m.range(at: 2), in: s)
            guard let inner else { continue }
            if last < r.lowerBound { out.append(.text(String(s[last..<r.lowerBound]))) }
            out.append(.math(String(s[inner])))
            last = r.upperBound
        }
        if last < s.endIndex { out.append(.text(String(s[last...]))) }
        return out
    }
}
