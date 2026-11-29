import SwiftUI

// The brand colours for SwiftUI, over the numbers in `BrandPalette`.
extension Color {
    static let obadhDeep = Color(hex: BrandPalette.deep)
    static let obadhTeal = Color(hex: BrandPalette.teal)
    static let obadhTealLight = Color(hex: BrandPalette.tealLight)
    static let obadhCharcoal = Color(hex: BrandPalette.charcoal)
    static let obadhCharcoalDeep = Color(hex: BrandPalette.charcoalDeep)
    static let obadhPaper = Color(hex: BrandPalette.paper)
    static let obadhPaperWarm = Color(hex: BrandPalette.paperWarm)

    /// Obadh's accent for the appearance it is drawn in: the deep blue on light,
    /// the teal on dark.
    static let obadhAccent = Color(nsColor: BrandPalette.accent)

    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
