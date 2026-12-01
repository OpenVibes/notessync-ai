import AppKit
import SwiftUI
import NotesSyncCore

/// One accent colour on a calm neutral palette; everything else is the system's.
enum Theme {
    static let accentNS = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.38, green: 0.60, blue: 1.0, alpha: 1)
            : NSColor(srgbRed: 0.16, green: 0.40, blue: 0.88, alpha: 1)
    }
    static let accent = Color(nsColor: accentNS)

    static let editorMaxWidth: CGFloat = 780
    static let bodySize: CGFloat = 16

    static func color(_ name: String, light: (CGFloat, CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat, CGFloat)) -> NSColor {
        NSColor(name: name) { appearance in
            let d = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = d ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: c.3)
        }
    }

    static let codeBackground = color("codeBg", light: (0.95, 0.95, 0.94, 1), dark: (0.17, 0.17, 0.18, 1))
    static let inlineCodeBackground = color("inlineCodeBg", light: (0.0, 0.0, 0.0, 0.06), dark: (1, 1, 1, 0.10))
    static let inlineCodeText = color("inlineCodeText", light: (0.78, 0.22, 0.30, 1), dark: (1.0, 0.55, 0.60, 1))
    static let marker = NSColor.tertiaryLabelColor
    static let quoteBar = color("quoteBar", light: (0, 0, 0, 0.82), dark: (1, 1, 1, 0.75))
    static let hairline = NSColor.separatorColor

    static func calloutTint(_ k: CalloutKind) -> (symbol: String, color: Color) {
        switch k {
        case .note: ("info.circle.fill", Color(nsColor: .systemBlue))
        case .tip: ("lightbulb.fill", Color(nsColor: .systemGreen))
        case .important: ("exclamationmark.bubble.fill", Color(nsColor: .systemPurple))
        case .warning: ("exclamationmark.triangle.fill", Color(nsColor: .systemOrange))
        case .caution: ("exclamationmark.octagon.fill", Color(nsColor: .systemRed))
        }
    }
}

extension Color {
    static let noteSecondary = Color(nsColor: .secondaryLabelColor)
    static let noteTertiary = Color(nsColor: .tertiaryLabelColor)
}
