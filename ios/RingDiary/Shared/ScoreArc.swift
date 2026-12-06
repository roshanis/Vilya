import SwiftUI
import WidgetKit

/// A score's arc on its track (docs/APP-DESIGN.md 3.3): the track (`Surface.track`), and the arc in the
/// metric's mark colour, inset by half the line, trimmed from 0 at the top (-90°), with a round cap. It holds
/// no state and no animation: `ScoreRing` animates `fraction` itself, and the home screen widget, which is
/// drawn once, passes the final value. A nil `fraction` (no score) draws only the track.
struct ScoreArc: View {
    let fraction: CGFloat?
    let color: Color
    let lineWidth: CGFloat
    /// The arc's opacity: below 1 for a score still in progress.
    var faded: Double = 1
    var track: Color = Surface.track
    /// The widget on a tinted or clear Home Screen: the arc takes the accent (`widgetAccentable`). The app
    /// never sets it.
    var accentable = false

    var body: some View {
        ZStack {
            Circle().strokeBorder(track, lineWidth: lineWidth)
            if let fraction {
                Circle()
                    .inset(by: lineWidth / 2)
                    .trim(from: 0, to: fraction)
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .opacity(faded)
                    .widgetAccentable(accentable)
            }
        }
    }
}
