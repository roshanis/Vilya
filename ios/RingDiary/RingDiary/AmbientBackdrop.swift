import RingDiaryCore
import SwiftUI

/// The Ambient look's backdrop for the top of Today (`AmbientLook`, RingDiaryCore): a faint tint that
/// fades down the card and a low horizon with a sun (a moon in the evening). It sits over the card at a
/// few percent between the card's fill and its text (never over a label), takes no taps and is hidden
/// from VoiceOver: decoration only, and every state it shows is
/// also in the words on the card. `glow` adds a thin ring around the sun on a personal-best day.
/// It never moves (no animation), and with Increase Contrast on it is left out.
struct AmbientBackdrop: View {
    let mood: AmbientLook.Mood
    var glow = false
    @Environment(\.colorSchemeContrast) private var contrast

    /// One hue per mood, the same in light and dark; the opacities below keep text contrast.
    private var tint: Color {
        switch mood {
        case .warm: return Color(light: 0xE9A23B, dark: 0xF0B45A)
        case .calm: return Color(light: 0x5B8DEF, dark: 0x7FA6F5)
        case .soft: return Color(light: 0x8FB09C, dark: 0x8FB09C)
        case .evening: return Color(light: 0x6C63C7, dark: 0x8C84E0)
        }
    }

    /// The gradient's strongest point (the card's top edge) and the opacity of each shape drawn over it.
    static let gradientTop = 0.06
    static let shape = 0.04

    var body: some View {
        if contrast != .increased {
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .top) {
                    // Every layer is faint enough that Ink.secondary text keeps 4.5:1 over the card even
                    // where the gradient and one shape meet (tests/test_ambient_look.py does the sum).
                    // The shapes never sit on each other: the line touches the disc's lower edge and the
                    // ring is wider than the disc.
                    LinearGradient(colors: [tint.opacity(Self.gradientTop), tint.opacity(0.02), tint.opacity(0)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: min(geo.size.height, 320))
                    // The horizon: a disc at the upper right resting on one short line, both barely there
                    // and both clear of the large number in the middle of the card.
                    Circle()
                        .fill(tint.opacity(Self.shape))
                        .frame(width: 54, height: 54)
                        .offset(x: w * 0.30, y: 22)
                    Rectangle()
                        .fill(tint.opacity(Self.shape))
                        .frame(width: w * 0.28, height: 0.5)
                        .offset(x: w * 0.30, y: 76)
                    if glow {
                        // A personal-best day: one thin ring around the sun.
                        Circle()
                            .strokeBorder(tint.opacity(Self.shape), lineWidth: 1.5)
                            .frame(width: 70, height: 70)
                            .offset(x: w * 0.30, y: 14)
                    }
                }
                .frame(width: w, height: geo.size.height, alignment: .top)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
