import RingDiaryCore
import SwiftUI
import WidgetKit

/// The widget's view for one entry: the face for its size, on the card colour, and the one link a tap opens
/// (Today, on the day of the scores shown; plain Today for every other state). On the Lock Screen WidgetKit
/// draws the faces without the card colour (Apple: "Displaying the right widget background").
struct WidgetRoot: View {
    let entry: ScoresEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        WidgetFace(state: entry.state, expiry: entry.expiry, size: size, accented: renderingMode == .accented)
            .containerBackground(Surface.card, for: .widget)
            .widgetURL(WidgetShare.openURL(day: WidgetDisplay.tapDay(entry.state)))
    }

    /// The face for each family the widget supports (`ScoresWidget`).
    private var size: FaceSize {
        switch family {
        case .systemMedium: return .medium
        case .accessoryCircular: return .circular
        case .accessoryRectangular: return .rectangular
        case .accessoryInline: return .inline
        default: return .small
        }
    }
}
