import AppKit
import SwiftUI

/// Colour tokens from the design file. Each has a dark and a light value; the system appearance picks one.
/// New messages, cards and the plan glide into place instead of snapping. Off with Reduce Motion.
enum Motion {
    static var settle: Animation? { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .smooth(duration: 0.35) }
    static var follow: Animation? { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .smooth(duration: 0.25) }
}

enum Palette {
    static let bg = token(0x0E0F12, 0xFFFFFF)
    static let sidebar = token(0x0A0B0D, 0xF5F5F7)
    static let surface = token(0x16181C, 0xF7F7F9)
    static let surface2 = token(0x1E2126, 0xEDEDF0)
    static let border = token(0x262930, 0xE3E3E8)
    static let borderStrong = token(0x5E6677, 0x89899E)
    static let text = token(0xECEDEF, 0x111214)
    static let text2 = token(0xA1A4AB, 0x5B5F68)
    static let text3 = token(0x8A8E96, 0x656971)
    static let accent = token(0x3D8BFF, 0x1163DF)
    static let reading = token(0xC9CBD0, 0x2A2C31)   // reply text: a touch softer than headings
    static let link = token(0x7FB0FF, 0x1163DF)
    static let codeTint = token(0x202227, 0xECECEF)  // behind `inline code`
    static let accentFill = token(0x1163DF, 0x1163DF)
    static let red = token(0xF2555A, 0xCD262B)
    static let redFill = token(0xCD262B, 0xCD262B)   // white text on it passes contrast
    static let redSoft = token(0x2C1416, 0xFBE9EA)
    static let green = token(0x34C77B, 0x167948)
    static let amber = token(0xF5A524, 0x905C07)
    static let purple = token(0xA371F7, 0x8250DF)   // merged pull requests, names in code
    static let accentSoft = token(0x14243D, 0xE7F0FD)
    static let onColor = token(0xFFFFFF, 0xFFFFFF)
    static let onModel = token(0x0E0F12, 0xFFFFFF)
    static let claude = token(0xD97757, 0xA94F30)
    static let gpt = token(0x19B38A, 0x0B7559)
    static let grok = token(0x9A8CF7, 0x624FE4)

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
    static let reading = Font.custom("Geist", size: 14)
    static let panel = Font.custom("Geist", size: 13)                 // the side panel: dense, like Claude's
    static let codeBlock = Font.custom("Geist Mono", size: 13)
}

/// Line heights to go with the sizes above (16/24, 14/20, 12/16).
extension View {
    func lineHeight(_ size: CGFloat, _ height: CGFloat) -> some View { lineSpacing(height - size * 1.2) }
}
