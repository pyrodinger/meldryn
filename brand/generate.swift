// Draws every Meldryn asset from one source: the five-part symbol in symbol.svg's geometry.
// Run from the repository root: swift brand/generate.swift
// The wordmark's typeface is provisional. To try another, change `wordmarkFont` and run again.
import AppKit
import CoreText
import SwiftUI

let wordmarkFont = "app/Resources/Fonts/Geist-SemiBold.ttf"
let tracking: CGFloat = -0.025   // em
let name = "Meldryn"

// MARK: The symbol (the approved geometry, in a 120 × 120 box: five blades turning around an open centre)

let partData = "M59 51 L89 20 L94 55 Z"
let partPoints = [CGPoint(x: 59, y: 51), CGPoint(x: 89, y: 20), CGPoint(x: 94, y: 55)]
let part: CGPath = {
    let p = CGMutablePath()
    p.addLines(between: partPoints)
    p.closeSubpath()
    return p
}()
let angles = [0, 72, 144, 216, 288]
let symbol: [CGPath] = angles.map { a in
    var t = CGAffineTransform(translationX: 60, y: 60).rotated(by: CGFloat(a) * .pi / 180).translatedBy(x: -60, y: -60)
    return part.copy(using: &t)!
}
/// Distance from the centre of rotation to the furthest point: the circle the symbol turns in.
let radius: CGFloat = partPoints.map { hypot($0.x - 60, $0.y - 60) }.max()!

// MARK: The wordmark, as outlines (y down, baseline at 0, in font units of 1 em = 1000)

let em: CGFloat = 1000
let descriptor = (CTFontManagerCreateFontDescriptorsFromURL(URL(fileURLWithPath: wordmarkFont) as CFURL) as! [CTFontDescriptor])[0]
let font = CTFontCreateWithFontDescriptor(descriptor, em, nil)
let capHeight = CTFontGetCapHeight(font)
let word: CGPath = {
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: name, attributes: [.init(kCTFontAttributeName as String): font, .init(kCTKernAttributeName as String): tracking * em]))
    let out = CGMutablePath()
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let n = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: n), at = [CGPoint](repeating: .zero, count: n)
        CTRunGetGlyphs(run, CFRange(), &glyphs); CTRunGetPositions(run, CFRange(), &at)
        for i in 0..<n {
            guard let g = CTFontCreatePathForGlyph(font, glyphs[i], nil) else { continue }
            out.addPath(g, transform: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: at[i].x, ty: 0))
        }
    }
    return out
}()
let wordBox = word.boundingBoxOfPath

// MARK: Layouts: where the symbol and the wordmark sit in a canvas

struct Layout {
    var size: CGSize
    var symbolCentre: CGPoint?, symbolRadius: CGFloat = 0
    var wordOrigin: CGPoint?, wordScale: CGFloat = 1   // origin: left ink edge on the baseline

    var symbolTransform: CGAffineTransform? {
        symbolCentre.map { CGAffineTransform(translationX: $0.x, y: $0.y).scaledBy(x: symbolRadius / radius, y: symbolRadius / radius).translatedBy(x: -60, y: -60) }
    }
    var wordTransform: CGAffineTransform? {
        wordOrigin.map { CGAffineTransform(translationX: $0.x, y: $0.y).scaledBy(x: wordScale, y: wordScale).translatedBy(x: -wordBox.minX, y: 0) }
    }
}

let cap: CGFloat = 100
let scale = cap / capHeight
let wordWidth = wordBox.width * scale
let descent = wordBox.maxY * scale
let clear: CGFloat = 50          // clear space: half a cap height on every side

let wordmark = Layout(size: CGSize(width: wordWidth + clear * 2, height: cap + descent + clear * 2),
                      wordOrigin: CGPoint(x: clear, y: clear + cap), wordScale: scale)
let horizontal: Layout = {
    let r: CGFloat = 80, gap: CGFloat = 44
    return Layout(size: CGSize(width: r * 2 + gap + wordWidth + clear * 2, height: r * 2 + clear * 2),
                  symbolCentre: CGPoint(x: clear + r, y: clear + r), symbolRadius: r,
                  wordOrigin: CGPoint(x: clear + r * 2 + gap, y: clear + r + cap / 2), wordScale: scale)
}()
let stacked: Layout = {
    let r: CGFloat = 130, gap: CGFloat = 70
    return Layout(size: CGSize(width: wordWidth + clear * 2, height: r * 2 + gap + cap + descent + clear * 2),
                  symbolCentre: CGPoint(x: clear + wordWidth / 2, y: clear + r), symbolRadius: r,
                  wordOrigin: CGPoint(x: clear, y: clear + r * 2 + gap + cap), wordScale: scale)
}()

// MARK: The app icon: Apple's 1024 grid, an 824 body with continuous corners

let iconBody = RoundedRectangle(cornerRadius: 185.4, style: .continuous).path(in: CGRect(x: 100, y: 100, width: 824, height: 824)).cgPath
let icon = Layout(size: CGSize(width: 1024, height: 1024), symbolCentre: CGPoint(x: 512, y: 512), symbolRadius: 272)

// MARK: Writing SVG

func f(_ v: CGFloat) -> String {
    let s = String(format: "%.3f", v)
    let t = s.replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    return t == "-0" ? "0" : t
}
func d(_ path: CGPath) -> String {
    var s = ""
    path.applyWithBlock { e in
        let p = e.pointee.points
        func at(_ i: Int) -> String { "\(f(p[i].x)) \(f(p[i].y))" }
        switch e.pointee.type {
        case .moveToPoint: s += "M" + at(0)
        case .addLineToPoint: s += "L" + at(0)
        case .addQuadCurveToPoint: s += "Q" + at(0) + " " + at(1)
        case .addCurveToPoint: s += "C" + at(0) + " " + at(1) + " " + at(2)
        case .closeSubpath: s += "Z"
        @unknown default: break
        }
    }
    return s
}
let partsSVG = angles.map { "    <path d=\"\(partData)\"" + ($0 == 0 ? "" : " transform=\"rotate(\($0) 60 60)\"") + "/>" }.joined(separator: "\n")

func svg(_ l: Layout, ink: String, label: String = name, under: String = "") -> String {
    var s = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \(f(l.size.width)) \(f(l.size.height))\" role=\"img\" aria-label=\"\(label)\">\n" + under
    if let c = l.symbolCentre {
        let k = String(format: "%.6f", l.symbolRadius / radius)
        s += "  <g fill=\"\(ink)\" transform=\"translate(\(f(c.x)) \(f(c.y))) scale(\(k)) translate(-60 -60)\">\n\(partsSVG)\n  </g>\n"
    }
    if var t = l.wordTransform { s += "  <path fill=\"\(ink)\" d=\"\(d(word.copy(using: &t)!))\"/>\n" }
    return s + "</svg>\n"
}
func symbolSVG(_ ink: String) -> String {
    "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 120 120\">\n  <g fill=\"\(ink)\">\n\(partsSVG)\n  </g>\n</svg>\n"
}

// MARK: Drawing PNG

func draw(_ l: Layout, in c: CGContext, ink: CGColor) {
    c.setFillColor(ink)
    if var t = l.symbolTransform { for p in symbol { c.addPath(p.copy(using: &t)!); c.fillPath() } }
    if var t = l.wordTransform { c.addPath(word.copy(using: &t)!); c.fillPath() }
}
func png(_ w: Int, _ h: Int, to file: String, _ body: (CGContext) -> Void) {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1)
    body(c)
    write(NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!, file)
}
func write(_ data: Data, _ file: String) {
    let url = URL(fileURLWithPath: file)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! data.write(to: url)
}
func write(_ s: String, _ file: String) { write(Data(s.utf8), file) }
let black = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1), white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

func drawIcon(_ c: CGContext, _ side: CGFloat) {
    c.saveGState(); c.scaleBy(x: side / 1024, y: side / 1024)
    c.addPath(iconBody); c.setFillColor(black); c.fillPath()
    draw(icon, in: c, ink: white)
    c.restoreGState()
}
func place(_ l: Layout, _ c: CGContext, centre: CGPoint, width: CGFloat, ink: CGColor) {
    let k = width / l.size.width
    c.saveGState(); c.translateBy(x: centre.x - width / 2, y: centre.y - l.size.height * k / 2); c.scaleBy(x: k, y: k)
    draw(l, in: c, ink: ink); c.restoreGState()
}

// MARK: Everything

let box = Layout(size: CGSize(width: 120, height: 120), symbolCentre: CGPoint(x: 60, y: 60), symbolRadius: radius)
write(symbolSVG("currentColor"), "brand/symbol/symbol.svg")
for (tone, hex, ink) in [("black", "#000000", black), ("white", "#FFFFFF", white)] {
    write(symbolSVG(hex), "brand/symbol/symbol-\(tone).svg")
    png(1024, 1024, to: "brand/symbol/symbol-\(tone).png") { $0.scaleBy(x: 1024 / 120, y: 1024 / 120); draw(box, in: $0, ink: ink) }
    for (id, l) in [("wordmark", wordmark), ("lockup-horizontal", horizontal), ("lockup-stacked", stacked)] {
        write(svg(l, ink: hex), "brand/wordmark/\(id)-\(tone).svg")
        let k = 2048 / l.size.width
        png(2048, Int((l.size.height * k).rounded()), to: "brand/wordmark/\(id)-\(tone).png") { $0.scaleBy(x: k, y: k); draw(l, in: $0, ink: ink) }
    }
}
write(svg(icon, ink: "#FFFFFF", under: "  <path fill=\"#000000\" d=\"\(d(iconBody))\"/>\n"), "brand/icon/app-icon.svg")
png(1024, 1024, to: "brand/icon/app-icon-1024.png") { drawIcon($0, 1024) }
// Full-bleed square, for profile pictures: the service crops its own shape.
png(1024, 1024, to: "brand/icon/avatar-1024.png") { c in
    c.setFillColor(black); c.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    draw(Layout(size: icon.size, symbolCentre: CGPoint(x: 512, y: 512), symbolRadius: 300), in: c, ink: white)
}
let set = NSTemporaryDirectory() + "AppIcon-\(getpid()).iconset"
for s in [16, 32, 128, 256, 512] {
    png(s, s, to: "\(set)/icon_\(s)x\(s).png") { drawIcon($0, CGFloat(s)) }
    png(s * 2, s * 2, to: "\(set)/icon_\(s)x\(s)@2x.png") { drawIcon($0, CGFloat(s * 2)) }
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set, "-o", "app/Resources/AppIcon.icns"]
try! tool.run(); tool.waitUntilExit()
try? FileManager.default.removeItem(atPath: set)
guard tool.terminationStatus == 0 else { fatalError("iconutil failed") }

// One picture of it all.
png(2400, 1600, to: "brand/overview.png") { c in
    c.setFillColor(white); c.fill(CGRect(x: 0, y: 0, width: 2400, height: 1600))
    c.setFillColor(black); c.fill(CGRect(x: 1200, y: 0, width: 1200, height: 800)); c.fill(CGRect(x: 0, y: 800, width: 1200, height: 800))
    place(horizontal, c, centre: CGPoint(x: 600, y: 400), width: 900, ink: black)
    place(box, c, centre: CGPoint(x: 1800, y: 400), width: 560, ink: white)
    place(stacked, c, centre: CGPoint(x: 600, y: 1200), width: 600, ink: white)
    var x: CGFloat = 1290
    for s in [512, 256, 128, 64, 32] as [CGFloat] {
        c.saveGState(); c.translateBy(x: x, y: 1200 - s / 2); drawIcon(c, s); c.restoreGState(); x += s + 12
    }
}
print("radius \(f(radius)); wordmark \(f(wordWidth)) × cap \(f(cap)), descent \(f(descent))")
