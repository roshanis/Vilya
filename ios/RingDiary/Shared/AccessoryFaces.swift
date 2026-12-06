import RingDiaryCore
import SwiftUI
import WidgetKit

/// The widget's Lock Screen faces (docs/APP-DESIGN.md 3.15), drawn by the widget and by the app's debug gallery.
/// Every text and every choice of text comes from `WidgetAccessory` in RingDiaryCore; this file only lays them
/// out. On the Lock Screen WidgetKit draws them in the vibrant mode, desaturated into one colour, so they set no
/// colour of their own: the round face is the system's capacity gauge, whose track and filled arc the system
/// draws apart in that mode, and the other faces are plain text. A nil `state` is the placeholder (before the
/// widget has its data, and on a locked phone): an empty ring and en dashes, no numbers. When iOS hides the face
/// instead (`redactionReasons` not empty), it draws the placeholder too, so neither a number nor the gauge's fill
/// tells a score.
struct AccessoryFace: View {
    let state: WidgetState?
    let expiry: WidgetExpiry?
    let face: WidgetAccessory.Face
    @Environment(\.redactionReasons) private var redactionReasons

    private var calendar: Calendar { .current }
    private var locale: Locale { .current }

    /// iOS draws a hidden copy of the face (a locked phone, or its own placeholder).
    private var scoresHidden: Bool { !redactionReasons.isEmpty }
    /// What the face draws: the entry's state and expiry, or the placeholder's (nil, nil) while hidden.
    private var shownState: WidgetState? { scoresHidden ? nil : state }
    private var shownExpiry: WidgetExpiry? { scoresHidden ? nil : expiry }

    var body: some View {
        // The Lock Screen sizes are fixed, so the text size stops at xLarge: there a header and two rows still fit
        // the 72pt rectangular height of the smaller phones.
        content
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .privacySensitive()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(WidgetAccessory.spoken(face, shownState, shownExpiry, calendar: calendar,
                                                       locale: locale))
    }

    @ViewBuilder private var content: some View {
        switch face {
        case .circular:
            circular(WidgetAccessory.circular(shownState))
        case .rectangular:
            rectangular(WidgetAccessory.rectangular(shownState, shownExpiry, locale: locale))
        case .inline:
            // One line of text, as the inline size allows: no font, colour or layout of its own.
            Text(WidgetAccessory.inline(shownState, shownExpiry, locale: locale))
        }
    }

    /// Readiness as the system's capacity gauge (a closed ring filled to the score) with the number inside and,
    /// for a score that is not today's, "Yesterday" or "Example" under it; for a state without scores, its
    /// symbol on the standard round background.
    @ViewBuilder private func circular(_ c: WidgetAccessory.Circular) -> some View {
        if let symbol = c.symbol {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: symbol)
                    .font(.title2)
            }
        } else {
            Gauge(value: c.fraction, in: 0...1) {
                Text(WidgetWording.readinessName)
            } currentValueLabel: {
                VStack(spacing: 0) {
                    Text(c.number ?? WidgetWording.noScore)
                        .font(c.marker == nil ? DashFont.rowNumber
                              : Font.system(.body, design: .rounded, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    // If the Mac finds the marker does not fit, show no number for a score that is not today's
                    // (its symbol, or the en dash in an empty ring); never the number without the marker.
                    if let marker = c.marker {
                        Text(marker)
                            .font(.caption2)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                }
            }
            .gaugeStyle(.accessoryCircularCapacity)
        }
    }

    /// The header line, then the two rows (each one line) or a state's sentence (up to two lines).
    private func rectangular(_ r: WidgetAccessory.Rectangular) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let header = r.header {
                Text(header)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            ForEach(Array(r.lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.body)
                    .lineLimit(r.lines.count == 1 ? 2 : 1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
