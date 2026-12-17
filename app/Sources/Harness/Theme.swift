import AppKit
import SwiftUI

@Observable
final class ReadingPreferences {
    static let shared = ReadingPreferences()
    var highContrast = UserDefaults.standard.bool(forKey: "highContrast")
    static func clamped(_ scale: Double) -> Double {
        scale.isFinite ? min(1.6, max(0.8, scale)) : 1
    }
    static var scale: CGFloat {
        clamped(UserDefaults.standard.object(forKey: "chatTextScale") as? Double ?? 1)
    }
}

/// Colour tokens from the design file. Each has a dark and a light value; the system appearance picks one.
/// New messages, cards and the plan glide into place instead of snapping. Off with Reduce Motion.
enum Motion {
    static var reduced: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || UserDefaults.standard.bool(forKey: "reduceMotion")
    }
    static var settle: Animation? { reduced ? nil : .smooth(duration: 0.35) }
    static var follow: Animation? { reduced ? nil : .smooth(duration: 0.25) }
}

enum Palette {
    private static var contrast: Bool {
        ReadingPreferences.shared.highContrast || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }
    private static let emphasis = token(0xEFF0F3, 0x141519)
    private static let outline = token(0x676A74, 0x787C84)
    static var border: Color { contrast ? outline : originalBorder }
    static var borderStrong: Color { contrast ? text2 : originalBorderStrong }
    static var text2: Color { contrast ? emphasis : originalText2 }
    static var text3: Color { contrast ? emphasis : originalText3 }
    static var reading: Color { contrast ? text : originalReading }
    static let bg = token(0x0A0B0C, 0xFFFFFF)
    static let sidebar = token(0x050506, 0xF3F3F5)
    static let surface = token(0x111214, 0xFAFAFB)
    static let surface2 = token(0x18191C, 0xEDEDF0)
    private static let originalBorder = token(0x1A1B1F, 0xE6E6EA)
    private static let originalBorderStrong = token(0x2A2C32, 0xD2D3D9)
    static let text = token(0xF0F1F3, 0x16171A)
    private static let originalText2 = token(0xA2A5AD, 0x5C606A)
    private static let originalText3 = token(0x858992, 0x636770)
    static let accent = token(0x5C9BFF, 0x1163DF)
    private static let originalReading = token(0xCFD1D6, 0x2B2D32)   // reply text: a touch softer than headings
    static let link = token(0x7FB0FF, 0x1163DF)
    static let codeTint = token(0x17181B, 0xECECEF)  // behind `inline code`
    static let accentFill = token(0x1163DF, 0x1163DF)
    static let red = token(0xF2555A, 0xCD262B)
    static let redFill = token(0xCD262B, 0xCD262B)   // white text on it passes contrast
    static let redSoft = token(0x2C1416, 0xFBE9EA)
    static let green = token(0x3CC682, 0x167948)
    static let amber = token(0xF0A93A, 0x8A5806)
    static let purple = token(0xA371F7, 0x8250DF)   // merged pull requests, names in code
    static let accentSoft = token(0x14233B, 0xE8F0FD)
    static let onColor = token(0xFFFFFF, 0xFFFFFF)
    static let onModel = token(0x0E0F12, 0xFFFFFF)
    static let claude = token(0xE2845F, 0xA94F30)
    static let gpt = token(0x2BC096, 0x0B7559)
    static let grok = token(0xA497FA, 0x624FE4)
    static let claudeSoft = token(0x2C1B14, 0xFBEEE8)
    static let gptSoft = token(0x0F2721, 0xE5F5F0)
    static let grokSoft = token(0x1F1B38, 0xEFEDFD)

    private static func token(_ dark: UInt32, _ light: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return rgb(isDark ? dark : light)
        })
    }

    private static func rgb(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

/// The five text styles. One family, three sizes.
enum Fonts {
    static let title = Font.custom("Geist", size: 16).weight(.semibold)
    static let body = Font.custom("Geist", size: 14)
    static let bodyStrong = Font.custom("Geist", size: 14).weight(.medium)
    static let small = Font.custom("Geist", size: 12)
    static let smallStrong = Font.custom("Geist", size: 12).weight(.medium)
    /// Code only: Geist Mono, the monospaced cut of our one font.
    static let mono = Font.custom("Geist Mono", size: 12)
    /// Replies and your messages: 14/22, as in Claude.
    static var reading: Font { .custom("Geist", size: 14 * ReadingPreferences.scale) }
    static let panel = Font.custom("Geist", size: 13)                 // the side panel: dense, like Claude's
    static var codeBlock: Font { .custom("Geist Mono", size: 13 * ReadingPreferences.scale) }
}

/// Line heights to go with the sizes above (16/24, 14/20, 12/16).
extension View {
    func lineHeight(_ size: CGFloat, _ height: CGFloat) -> some View { lineSpacing(height - size * 1.2) }
}
