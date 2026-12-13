import RingDiaryCore
import SwiftUI

/// The Ambient look's backdrop for the top of Today (`AmbientLook`, RingDiaryCore): a faint tint that
/// fades down the card and a low horizon with a sun (a moon in the evening). It sits over the card at a
/// few percent, takes no taps and is hidden from VoiceOver: decoration only, and every state it shows is
/// also in the words on the card. `glow` adds a soft halo behind the large number on a personal-best day.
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

    var body: some View {
        if contrast != .increased {
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .top) {
                    LinearGradient(colors: [tint.opacity(0.16), tint.opacity(0.04), tint.opacity(0)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: min(geo.size.height, 320))
                    if glow {
                        Circle()
                            .fill(RadialGradient(colors: [tint.opacity(0.22), tint.opacity(0)],
                                                 center: .center, startRadius: 0, endRadius: 110))
                            .frame(width: 220, height: 220)
                            .offset(y: 20)
                    }
                    // The horizon: a disc low on the right and one thin line, both barely there.
                    Circle()
                        .fill(tint.opacity(mood == .evening ? 0.10 : 0.14))
                        .frame(width: 54, height: 54)
                        .offset(x: w * 0.30, y: 26)
                    Rectangle()
                        .fill(tint.opacity(0.18))
                        .frame(width: w, height: 0.5)
                        .offset(y: 66)
                }
                .frame(width: w, height: geo.size.height, alignment: .top)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
