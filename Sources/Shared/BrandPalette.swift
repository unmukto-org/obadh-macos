import AppKit

/// The icon's palette, as numbers: gradient #16506F to #3CBFBC on #1E2124
/// charcoal. Every target reads its brand colours from here, so the installer, the
/// updater and the input method's own windows cannot drift apart.
///
/// SwiftUI's `Color.obadh…` (Sources/Distribution/Brand.swift and
/// Sources/Tutorial) are these same values.
enum BrandPalette {
    static let deep: UInt32 = 0x16506F
    static let teal: UInt32 = 0x3CBFBC
    static let tealLight: UInt32 = 0x7FE3DF
    static let charcoal: UInt32 = 0x1E2124
    static let charcoalDeep: UInt32 = 0x15181A
    static let paper: UInt32 = 0xF3F5F6
    static let paperWarm: UInt32 = 0xFFFFFF

    static func color(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    /// The accent's value for an appearance: the deep blue on a light surface and
    /// the teal on a dark one, which is how the wordmark and the installer's
    /// symbols already use the pair. Each is the end of the gradient that stands
    /// out against that surface (about 7:1 against the menu material either way;
    /// the teal on white would be 2:1). With Increase Contrast on, dark gets the
    /// lighter teal.
    static func accentHex(dark: Bool, highContrast: Bool = false) -> UInt32 {
        guard dark else { return deep }
        return highContrast ? tealLight : teal
    }

    /// Obadh's accent, following the appearance it is drawn in.
    static let accent = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        return color(accentHex(dark: dark, highContrast: highContrast))
    }

    /// WCAG relative luminance of an sRGB colour.
    static func luminance(_ hex: UInt32) -> Double {
        func channel(_ value: UInt32) -> Double {
            let c = Double(value & 0xFF) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(hex >> 16) + 0.7152 * channel(hex >> 8) + 0.0722 * channel(hex)
    }

    /// WCAG contrast ratio between two sRGB colours, 1 to 21.
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
}
