import RingDiaryCore
import SwiftUI

#if DEBUG && targetEnvironment(simulator)
/// Sample mode only (debug Simulator builds, for screenshots): `RING_DIARY_DEMO_SCREEN=widget` and its pages
/// (`WidgetSamples.page(screen:)`) draw the widget's faces over the tabs (the home screen faces, and on the
/// `widget-lock` pages the three Lock Screen faces), from the made-up samples of `WidgetSamples`, never the
/// phone's data. It reads no keychain entry, so it shows every face in any build. Nothing for any other
/// screen.
struct WidgetGalleryScreen: View {
    @EnvironmentObject var model: SummaryModel

    var body: some View {
        if model.isDemo, let page = WidgetSamples.page(screen: model.demoScreen ?? "") {
            WidgetGallery(page: page)
        }
    }
}

/// One page of faces, each in its widget's size on the card colour with rounded corners, under a caption that
/// names the state. A Lock Screen page shows each sample's round, rectangular and one-line faces, white on a
/// dark panel; the app draws them in full colour, not in the Lock Screen's vibrant mode, and draws a stand-in
/// for the round background that WidgetKit draws only inside a widget.
struct WidgetGallery: View {
    let page: WidgetSamples.Page

    var body: some View {
        let samples = WidgetSamples.samples(on: page, now: Date(), calendar: .current)
        let columns = page.size == .small ? 2 : 1
        VStack(alignment: .leading, spacing: Space.m) {
            ForEach(Array(stride(from: 0, to: samples.count, by: columns)), id: \.self) { start in
                HStack(alignment: .top, spacing: Space.m) {
                    ForEach(samples[start..<min(start + columns, samples.count)], id: \.title) { sample in
                        tile(sample)
                    }
                }
            }
        }
        .padding(Space.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Surface.page)
    }

    @ViewBuilder private func tile(_ sample: WidgetSamples.Sample) -> some View {
        if page.size == .lockScreen {
            lockScreenTile(sample)
        } else {
            homeTile(sample)
        }
    }

    private func homeTile(_ sample: WidgetSamples.Sample) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(sample.title)
                .font(.caption)
                .foregroundStyle(Ink.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            WidgetFace(state: sample.moment?.state, expiry: sample.moment?.expiry,
                       size: page.size == .medium ? .medium : .small, accented: false)
                .padding(Space.l)
                .frame(width: page.size == .small ? 170 : 364, height: 170)
                .background(Surface.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
        .frame(width: page.size == .small ? 170 : 364, alignment: .leading)
    }

    /// The three Lock Screen faces in the sizes of a 430pt wide iPhone: round 76 x 76, rectangular 172 x 76,
    /// one line 257 x 26, each clipped to its size so a face can never spill over the next one.
    private func lockScreenTile(_ sample: WidgetSamples.Sample) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(sample.title)
                .font(.caption)
                .foregroundStyle(Ink.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.m) {
                    ZStack {
                        // Stands in for AccessoryWidgetBackground, which draws nothing outside a widget, so the
                        // round face of a state without scores shows its disc here too. Gallery only: the
                        // widget's own face keeps AccessoryWidgetBackground. White at 20% shows on the black
                        // panel in light and in dark mode.
                        if WidgetAccessory.circular(sample.moment?.state).symbol != nil {
                            Circle().fill(Color.white.opacity(0.2))
                        }
                        WidgetFace(state: sample.moment?.state, expiry: sample.moment?.expiry, size: .circular,
                                   accented: false)
                    }
                    .frame(width: 76, height: 76)
                    .clipped()
                    WidgetFace(state: sample.moment?.state, expiry: sample.moment?.expiry, size: .rectangular,
                               accented: false)
                        .frame(width: 172, height: 76)
                        .clipped()
                }
                WidgetFace(state: sample.moment?.state, expiry: sample.moment?.expiry, size: .inline, accented: false)
                    .lineLimit(1)
                    .frame(width: 257, height: 26, alignment: .leading)
                    .clipped()
            }
            .padding(Space.m)
            .foregroundStyle(Color.white)
            .background(Color.black, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .environment(\.colorScheme, .dark)
        }
    }
}
#endif
