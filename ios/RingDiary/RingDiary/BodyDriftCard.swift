import RingKit
import SwiftUI

/// The early-warning nudge (#109) on a day's page, under the score rings: shown only on a day whose night
/// and the nights before it had at least two of resting heart rate, HRV and skin temperature off the
/// person's usual for 3 nights or more (`BodyDrift`, rules in docs/SCORES.md "Early-warning nudge").
/// "What changed" lists the signals off on the day's own night. From 5 nights it adds one line that a
/// doctor's view may help. Fixed sentences only; no condition is named and no score changes.
struct BodyDriftCard: View {
    let drift: BodyDrift
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Your last few nights").font(DashFont.cardTitle).foregroundStyle(Ink.primary)
                .accessibilityAddTraits(.isHeader)
            Text(drift.headline).font(DashFont.body).foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
            if !drift.doctorLine.isEmpty {
                Text(drift.doctorLine).font(DashFont.body).foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                open.toggle()
            } label: {
                Label("What changed", systemImage: open ? "chevron.up" : "chevron.down")
                    .font(DashFont.caption)
            }
            .buttonStyle(.borderless)
            if open {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(drift.signals, id: \.rawValue) { signal in
                        Text(signal.words).font(DashFont.caption).foregroundStyle(Ink.primary)
                    }
                    Text("Compared with your own usual from the 4 weeks before. Not a medical device.")
                        .font(DashFont.caption).foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .dashCard()
    }
}
