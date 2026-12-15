import SwiftUI

/// Roshi Ring (docs/IPHONE.md): reads the smart ring directly over Bluetooth on this iPhone, stores raw
/// Bluetooth replies and derived readings locally in SQLite, and computes scores, trends, morning notes,
/// and reports on device with zero network requests.
@main
struct RingDiaryApp: App {
    @StateObject private var model = SummaryModel()
    @StateObject private var ring = RingSyncModel.shared
    /// Sending sleep and steps to Apple Health, off until turned on (the Ring tab's "Apple Health" card).
    @StateObject private var health = HealthExportModel.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // At every launch, also a background one for Bluetooth or a refresh: the ring link must exist
        // early so iOS can hand back a pending connect (state restoration).
        RingSyncModel.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(ring)
                .environmentObject(health)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        ring.appBecameActive()
                    }
                }
        }
        .backgroundTask(.appRefresh(RingBackground.refreshTaskID)) {
            await RingSyncModel.shared.backgroundRefresh()
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: SummaryModel
    @EnvironmentObject var ring: RingSyncModel

    var body: some View {
        Group {
            if model.isDemo || ring.startedWithRing || ring.hasRing || ring.phoneSummary != nil || ring.phoneHasData {
                MainTabs()
            } else {
                SetupView()
                    // The first screen has no tabs: a tab asked for by a notification tap is dropped at once,
                    // so it can never switch the tabs when they appear later.
                    .onChange(of: ring.requestedTab, initial: true) { _, requested in
                        if requested != nil { ring.requestedTab = nil }
                    }
            }
        }
        // Monochrome: every hue already means a metric, so buttons and controls are near-black
        // (near-white in dark mode). The one prominent button on a screen has its own green fill
        // (Surface.prominent) while it is enabled. Toggles keep green (a black switch reads as off).
        .tint(Ink.accent)
#if DEBUG && targetEnvironment(simulator)
        // Sample mode only: RING_DIARY_DEMO_SCREEN=widget (and its pages) draws the widget's faces over it.
        .overlay { WidgetGalleryScreen() }
#endif
    }
}
