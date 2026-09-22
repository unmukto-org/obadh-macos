import SwiftUI

// The icon's palette, reused so the app and the mark read as one thing.
// Gradient #16506F → #3CBFBC on #1E2124 charcoal.
//
// Ported from obadh-ios so first run looks the same on both. Only the platform
// types differ (NSFont for UIFont); the values are shared, and Kohinoor Bangla
// ships on macOS as well, so the Bangla scale carries over unchanged.
extension Color {
    static let obadhDeep = Color(hex: 0x16506F)
    static let obadhTeal = Color(hex: 0x3CBFBC)
    static let obadhTealLight = Color(hex: 0x7FE3DF)
    static let obadhCharcoal = Color(hex: 0x1E2124)
    static let obadhCharcoalDeep = Color(hex: 0x15181A)
    static let obadhPaper = Color(hex: 0xF3F5F6)
    static let obadhPaperWarm = Color(hex: 0xFFFFFF)

    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

enum BrandGradient {
    /// Runs light-to-dark on paper and dark-to-light on charcoal, so the wordmark
    /// never fades into its own background at either end of the sweep.
    static func wordmark(_ scheme: ColorScheme) -> LinearGradient {
        LinearGradient(
            colors: scheme == .dark ? [.obadhTealLight, .obadhTeal] : [.obadhDeep, .obadhTeal],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// Stops short of the bright teal end: white label text needs the darker half
    /// to stay legible.
    static let action = LinearGradient(
        colors: [.obadhDeep, Color(hex: 0x26839A)],
        startPoint: .leading,
        endPoint: .trailing
    )
}

/// One scale for the whole first-run flow. Headings are rounded, matching the
/// wordmark and the curve of the অ in the mark; body stays SF Pro, which rounded
/// reads childish at.
enum BrandFont {
    static func wordmark(_ size: CGFloat) -> Font {
        .system(size: size, weight: .bold, design: .rounded)
    }

    static let title = Font.system(size: 26, weight: .bold, design: .rounded)
    static let body = Font.system(size: 15, weight: .regular)
    static let caption = Font.system(size: 13, weight: .regular)

    /// Only Light/Regular/Semibold exist. Asking for a weight the family does not
    /// have silently returns nil, so fall back to the system face rather than
    /// render nothing.
    static func bangla(_ size: CGFloat, weight: Weight = .semibold) -> Font {
        guard let font = NSFont(name: weight.postScriptName, size: size) else {
            return .system(size: size, weight: weight.systemWeight)
        }
        return Font(font)
    }

    enum Weight {
        case light, regular, semibold

        var postScriptName: String {
            switch self {
            case .light: "KohinoorBangla-Light"
            case .regular: "KohinoorBangla-Regular"
            case .semibold: "KohinoorBangla-Semibold"
            }
        }

        var systemWeight: Font.Weight {
            switch self {
            case .light: .light
            case .regular: .regular
            case .semibold: .semibold
            }
        }
    }
}

/// Two slow brand glows over a near-black (never pure black) base. Pure #000 reads
/// as "unstyled"; the charcoal from the icon reads as a decision.
///
/// Everything is sized as a fraction of the container, so it holds at any window
/// size rather than at one tuned size.
struct BrandBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var driftA = false
    @State private var driftB = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height

            ZStack {
                base

                glow(.obadhTeal, opacity: scheme == .dark ? 0.30 : 0.22, diameter: width * 1.35)
                    .offset(
                        x: width * 0.06 + width * (driftA ? 0.05 : -0.05),
                        y: -height * 0.30 + height * (driftA ? 0.025 : -0.025)
                    )
                    .scaleEffect(driftA ? 1.06 : 0.95)
                    .animation(.easeInOut(duration: 9).repeatForever(autoreverses: true), value: driftA)

                glow(secondary, opacity: scheme == .dark ? 0.34 : 0.18, diameter: width * 1.15)
                    .offset(
                        x: -width * 0.30 + width * (driftB ? -0.045 : 0.045),
                        y: height * 0.32 + height * (driftB ? 0.03 : -0.03)
                    )
                    .scaleEffect(driftB ? 0.94 : 1.07)
                    .animation(.easeInOut(duration: 13).repeatForever(autoreverses: true), value: driftB)
            }
            .frame(width: width, height: height)
        }
        .ignoresSafeArea()
        .onAppear(perform: startDrift)
    }

    /// On charcoal the deep blue reads as light. Over near-white it reads as a grey
    /// smudge, so light mode gets a luminous blue-teal instead of the dark brand blue.
    private var secondary: Color {
        scheme == .dark ? .obadhDeep : Color(hex: 0x2E9FBF)
    }

    private var base: some View {
        LinearGradient(
            colors: scheme == .dark
                ? [.obadhCharcoal, .obadhCharcoalDeep]
                : [.obadhPaperWarm, .obadhPaper],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private func glow(_ color: Color, opacity: Double, diameter: CGFloat) -> some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [color.opacity(opacity), color.opacity(0)],
                    center: .center,
                    startRadius: 0,
                    endRadius: diameter / 2
                )
            )
            .frame(width: diameter, height: diameter)
            .blur(radius: diameter * 0.07)
    }

    /// Two incommensurate periods, so the pair never settles into a visible pulse.
    ///
    /// The repeating animation is declared on the views with `.animation(_:value:)`
    /// rather than wrapped around these assignments: a `withAnimation` issued from
    /// `onAppear` runs before the view is on screen and SwiftUI discards it, so the
    /// state flips and nothing moves.
    private func startDrift() {
        guard !reduceMotion else { return }
        driftA = true
        driftB = true
    }
}

/// The app mark, lit so it separates from the background rather than dissolving
/// into it, with a slow float and a breathing pool of light behind it.
///
/// All of it is off under Reduce Motion.
struct BrandMark: View {
    var size: CGFloat = 104

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var floating = false
    @State private var pulsing = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous)
    }

    var body: some View {
        // The app icon itself, so the mark and the Dock/menu-bar identity cannot
        // drift apart the way a separately maintained asset would.
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: 18, y: 12)
            .shadow(color: .obadhTeal.opacity(0.30), radius: 28)
            .offset(y: floating ? -4 : 4)
            .animation(.easeInOut(duration: 3.6).repeatForever(autoreverses: true), value: floating)
            // A pool of light directly behind the mark: without it the charcoal
            // squircle sits on charcoal and reads as a smudge. As a background it
            // overflows freely without inflating the mark's frame.
            .background(spotlight)
            .onAppear(perform: startAmbientMotion)
    }

    private var spotlight: some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [.obadhTeal.opacity(0.42), .obadhDeep.opacity(0.20), .clear],
                    center: .center,
                    startRadius: 0,
                    endRadius: size * 1.35
                )
            )
            .frame(width: size * 2.7, height: size * 2.7)
            .blur(radius: 22)
            .scaleEffect(pulsing ? 1.06 : 0.94)
            .opacity(pulsing ? 1 : 0.85)
            .animation(.easeInOut(duration: 5.2).repeatForever(autoreverses: true), value: pulsing)
    }

    private func startAmbientMotion() {
        guard !reduceMotion else { return }
        floating = true
        pulsing = true
    }
}

/// Staggered fade-and-rise. `index` orders the cascade; a step change re-triggers it.
struct Reveal: ViewModifier {
    let index: Int
    let isVisible: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(isVisible ? 1 : 0)
            .offset(y: reduceMotion || isVisible ? 0 : 14)
            .blur(radius: reduceMotion || isVisible ? 0 : 3)
            .animation(
                .smooth(duration: 0.55).delay(reduceMotion ? 0 : Double(index) * 0.08),
                value: isVisible
            )
    }
}

extension View {
    func reveal(_ index: Int, isVisible: Bool) -> some View {
        modifier(Reveal(index: index, isVisible: isVisible))
    }
}

struct BrandButtonStyle: ButtonStyle {
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(BrandGradient.action, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(isHovering ? 0.22 : 0), lineWidth: 1))
            .shadow(color: .obadhDeep.opacity(0.35), radius: 14, y: 6)
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
            // A pointer exists here, unlike on the phone, so the button answers it.
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.15), value: isHovering)
    }
}
