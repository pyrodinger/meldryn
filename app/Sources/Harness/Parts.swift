import AppKit
import SwiftUI

/// A blue arc turned by Core Animation, so it costs no app CPU while it spins.
struct Spinner: NSViewRepresentable {
    var size: CGFloat = 12

    func makeNSView(context: Context) -> NSView {
        let view = SpinnerView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? { CGSize(width: size, height: size) }

    final class SpinnerView: NSView {
        private let arc = CAShapeLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            arc.fillColor = nil
            arc.lineWidth = 1.5
            arc.lineCap = .round
            arc.strokeEnd = 0.7
            layer?.addSublayer(arc)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            arc.frame = bounds
            arc.path = CGPath(ellipseIn: bounds.insetBy(dx: 1, dy: 1), transform: nil)
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { arc.removeAllAnimations(); return }
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -2 * Double.pi
            spin.duration = 0.9
            spin.repeatCount = .infinity
            arc.add(spin, forKey: "spin")
        }
        override func viewDidChangeEffectiveAppearance() { updateColor() }
        override func viewWillDraw() { updateColor() }
        private func updateColor() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                arc.strokeColor = NSColor(Palette.accent).cgColor
            }
        }
    }
}

/// The companies whose tools we drive. Each is shown by its own logo.
enum Provider: String {
    case claude, openai, grok

    var name: String {
        switch self { case .claude: "Claude"; case .openai: "ChatGPT"; case .grok: "Grok" }
    }
    /// What the chat calls the model: "Claude has a question", "Message GPT…".
    var agent: String {
        switch self { case .claude: "Claude"; case .openai: "GPT"; case .grok: "Grok" }
    }
    /// The tool that runs it.
    var tool: String {
        switch self { case .claude: "Claude Code"; case .openai: "Codex"; case .grok: "Grok Build" }
    }
    static func of(_ model: String) -> Provider {
        model.hasPrefix("gpt") || model.hasPrefix("o3") || model.hasPrefix("o4") || model.hasPrefix("codex") ? .openai
            : model.hasPrefix("grok") ? .grok : .claude
    }
    /// Claude's mark is orange; OpenAI's and Grok's are one-colour marks.
    var tint: Color {
        switch self { case .claude: Palette.claude; case .openai, .grok: Palette.text }
    }
    var logo: NSImage? { Self.logos[self] ?? nil }

    private static let logos: [Provider: NSImage?] = Dictionary(uniqueKeysWithValues: [Provider.claude, .openai, .grok].map { p in
        let url = Bundle.main.resourceURL?.appendingPathComponent("Logos/\(p.rawValue).svg")
        let image = url.flatMap(NSImage.init(contentsOf:))
        image?.isTemplate = true
        return (p, image)
    })
}

/// A model's face: its company's logo on a neutral disc.
struct Avatar: View {
    var provider: Provider = .claude
    var size: CGFloat = 28

    var body: some View {
        Circle().fill(Palette.surface2).frame(width: size, height: size)
            .overlay {
                if let logo = provider.logo {
                    Image(nsImage: logo).resizable().renderingMode(.template).interpolation(.high)
                        .foregroundStyle(provider.tint)
                        .frame(width: size * 0.58, height: size * 0.58)
                }
            }
            .accessibilityLabel(provider.name)
    }
}

struct PrimaryButton: View {
    let label: String
    var icon: String?
    var fill = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).font(.system(size: 12, weight: .semibold)) }
                Text(label).font(Fonts.smallStrong)
            }
            .foregroundStyle(Palette.onColor)
            .padding(.horizontal, 12)
            .frame(maxWidth: fill ? .infinity : nil)
            .frame(height: 32)
            .background(Palette.accentFill, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// For the one button that deletes something.
struct DangerButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label).font(Fonts.smallStrong).foregroundStyle(Palette.onColor)
                .padding(.horizontal, 12).frame(height: 32)
                .background(Palette.redFill, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SecondaryButton: View {
    let label: String
    var icon: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).font(.system(size: 10, weight: .semibold)) }
                Text(label).font(Fonts.smallStrong)
            }
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.borderStrong))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct GhostButton: View {
    let label: String
    var icon: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).font(.system(size: 12)) }
                Text(label).font(Fonts.smallStrong)
            }
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 8)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Local view state. Stands in for @State, whose macro needs Xcode's toolchain.
final class Box<T>: ObservableObject {
    @Published var value: T
    init(_ value: T) { self.value = value }
}

/// Three small bars that rise and fall out of step, like a level meter: Harness's "working" mark.
/// Core Animation runs it, so it costs no app CPU.
struct LevelBars: NSViewRepresentable {
    var color: Color

    func makeNSView(context: Context) -> BarsView { BarsView(color: color) }
    func updateNSView(_ v: BarsView, context: Context) { v.color = color }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: BarsView, context: Context) -> CGSize? { CGSize(width: 12, height: 12) }

    final class BarsView: NSView {
        var color: Color { didSet { updateColor() } }
        private let bars = (0..<3).map { _ in CALayer() }

        init(color: Color) {
            self.color = color
            super.init(frame: NSRect(x: 0, y: 0, width: 12, height: 12))
            wantsLayer = true
            for (i, b) in bars.enumerated() {
                b.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                b.frame = CGRect(x: CGFloat(i) * 4.5, y: 0, width: 3, height: 12)
                b.cornerRadius = 1.5
                layer?.addSublayer(b)
            }
        }
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateColor()
            for (i, b) in bars.enumerated() {
                b.removeAllAnimations()
                guard window != nil else { continue }
                let level = CAKeyframeAnimation(keyPath: "transform.scale.y")
                level.values = [[0.4, 1, 0.55, 0.85, 0.4], [1, 0.45, 0.9, 0.5, 1], [0.6, 0.85, 0.4, 1, 0.6]][i]
                level.duration = 1.2
                level.repeatCount = .infinity
                level.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                b.add(level, forKey: "level")
            }
        }
        override func viewDidChangeEffectiveAppearance() { updateColor() }
        private func updateColor() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let c = NSColor(color).cgColor
                bars.forEach { $0.backgroundColor = c }
            }
        }
    }
}

/// Text with a slow light sweep across it while something is happening.
struct Glow: View {
    let text: String
    @StateObject private var phase = Box(-1.0)

    var body: some View {
        Text(text).font(Fonts.smallStrong).foregroundStyle(Palette.text2).lineLimit(1)
            .overlay {
                GeometryReader { g in
                    LinearGradient(colors: [.clear, Palette.text, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: max(40, g.size.width / 2))
                        .offset(x: phase.value * g.size.width)
                }
                .mask(Text(text).font(Fonts.smallStrong).lineLimit(1))
                .allowsHitTesting(false)
            }
            .onAppear { withAnimation(.linear(duration: 1.8).repeatForever(autoreverses: false)) { phase.value = 1.2 } }
    }
}
