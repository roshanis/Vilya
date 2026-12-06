import RingDiaryCore
import SwiftUI
import WidgetKit

/// Roshi Ring's widget: today's Readiness and Sleep, in a small and a medium size on the Home Screen and in
/// three sizes on the Lock Screen (a round, a rectangular and a one-line one). It reads only
/// `widget.json`, which the app keeps in the keychain group they share (`ScoresProvider`), and links only
/// RingDiaryCore, never the ring code (tests/test_ios_project.py). Its rules and texts come from
/// `WidgetDisplay` and `WidgetWording`, its kind from `WidgetShare`. Named apart from its module (the target
/// `RingWidget`), so no name means both.
@main
struct ScoresWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetShare.widgetKind, provider: ScoresProvider()) { entry in
            WidgetRoot(entry: entry)
        }
        .configurationDisplayName(WidgetWording.galleryName)
        .description(WidgetWording.galleryDescription)
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}
