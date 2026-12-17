import AppKit
import SwiftUI

extension View {
    /// The pointing hand, for something that opens a page or file.
    @ViewBuilder func hand() -> some View {
        if #available(macOS 15, *) { pointerStyle(.link) } else { self }
    }
}

/// Over the links in a reply. The words can be selected, so macOS shows the text cursor everywhere in them,
/// links too; this puts the pointing hand, and the click, on each link and leaves the rest to the text.
struct LinkHands: NSViewRepresentable {
    let words: AttributedString
    @Environment(\.openURL) private var openURL

    func makeNSView(context: Context) -> Hands { Hands() }
    func updateNSView(_ v: Hands, context: Context) {
        v.open = { openURL($0) }
        if v.words != words { v.words = words; v.place() }
    }
    func sizeThatFits(_ p: ProposedViewSize, nsView: Hands, context: Context) -> CGSize? {
        CGSize(width: p.width ?? 0, height: p.height ?? 0)
    }

    final class Hands: NSView {
        var words = AttributedString()
        var open: (URL) -> Void = { _ in }
        private(set) var spots: [(rect: CGRect, url: URL)] = []
        private var pressed: URL?
        override var isFlipped: Bool { true }

        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place() }

        /// Lays the words out as the text does, to find where each link sits; one that wraps has a spot per line.
        func place() {
            spots = []
            defer { updateTrackingAreas(); window?.invalidateCursorRects(for: self) }
            guard bounds.width > 0 else { return }
            let style = NSMutableParagraphStyle(); style.lineSpacing = 22 - 14 * 1.2
            let storage = NSTextStorage(attributedString: TagOverlay.fonted(words))
            storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: storage.length))
            let layout = NSLayoutManager(), box = NSTextContainer(size: CGSize(width: bounds.width + 0.5, height: .greatestFiniteMagnitude))
            box.lineFragmentPadding = 0
            layout.addTextContainer(box); storage.addLayoutManager(layout)
            for run in words.runs {
                guard let url = run.link else { continue }
                let glyphs = layout.glyphRange(forCharacterRange: NSRange(run.range, in: words), actualCharacterRange: nil)
                layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: box) { r, _ in
                    self.spots.append((r.insetBy(dx: -1, dy: 0), url))
                }
            }
        }

        private func link(_ e: NSEvent) -> URL? { let p = convert(e.locationInWindow, from: nil); return spots.first { $0.rect.contains(p) }?.url }

        override func hitTest(_ p: NSPoint) -> NSView? {
            let at = superview.map { convert(p, from: $0) } ?? p
            return spots.contains { $0.rect.contains(at) } ? self : nil
        }
        override func resetCursorRects() { for s in spots { addCursorRect(s.rect, cursor: .pointingHand) } }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            for s in spots { addTrackingArea(NSTrackingArea(rect: s.rect, options: [.cursorUpdate, .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self)) }
        }
        override func cursorUpdate(with e: NSEvent) { NSCursor.pointingHand.set() }
        override func mouseEntered(with e: NSEvent) { NSCursor.pointingHand.set() }
        override func mouseMoved(with e: NSEvent) { if link(e) != nil { NSCursor.pointingHand.set() } }

        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
        override func mouseDown(with e: NSEvent) { pressed = link(e) }
        override func mouseUp(with e: NSEvent) { if let u = pressed, link(e) == u { open(u) }; pressed = nil }
        override func menu(for e: NSEvent) -> NSMenu? {
            guard let u = link(e) else { return nil }
            let m = NSMenu()
            for (title, action) in [("Open", #selector(openIt(_:))), ("Copy link", #selector(copyIt(_:)))] {
                let i = NSMenuItem(title: title, action: action, keyEquivalent: ""); i.target = self; i.representedObject = u; m.addItem(i)
            }
            return m
        }
        @objc private func openIt(_ i: NSMenuItem) { if let u = i.representedObject as? URL { open(u) } }
        @objc private func copyIt(_ i: NSMenuItem) {
            guard let u = i.representedObject as? URL else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(u.scheme == PathLink.scheme ? u.path : u.absoluteString, forType: .string)
        }
    }
}
